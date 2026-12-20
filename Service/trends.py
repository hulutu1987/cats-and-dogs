"""Permission-filtered topics derived from the visible public timeline."""
from collections import OrderedDict
from copy import deepcopy
import re
from threading import Lock
import unicodedata

from storage import POST_CTE, now


WINDOW = 7 * 86400
REFRESH = 600
PUBLIC = "p.visibility='public' AND p.review_status='published' AND (p.original IS NULL OR EXISTS(SELECT 1 FROM posts o WHERE o.id=p.original AND o.visibility='public' AND o.review_status='published'))"


def topic_key(value):
    return unicodedata.normalize("NFKC",value).strip().strip("#").strip().casefold()


def extract(text):
    text = unicodedata.normalize("NFKC",text)
    # Capture simple Unicode hashtags and paired, multiword hashtags such as #街头 摄影#.
    matches = []
    paired = re.compile(r"#([\w][\w\-]*(?:[ \t]+[\w][\w\-]*)*)#")
    def consume(match):
        matches.append((match.start(),match[1]))
        return " "*(match.end()-match.start())
    remaining = paired.sub(consume,text)
    matches.extend((m.start(),m[1]) for m in re.finditer(r"#([\w][\w\-]*)",remaining))
    found = [name[:40] for _,name in sorted(matches)]
    if not found:
        # Small feeds without hashtags can still browse a real introductory topic.
        intro = re.split(r"[\n。！？，、；：.!?,;:]",text.strip(),maxsplit=1)[0].strip(" \t#“”‘’\042'《》")
        words = intro.split()
        if len(words)>5:
            intro = " ".join(words[:5])
        if len(intro)>24:
            intro = intro[:24].rstrip()
        if len(intro)>=2 and any(c.isalnum() for c in intro):
            found = [intro]
    seen = set()
    for name in found[:12]:
        key = topic_key(name)
        if key and key not in seen:
            seen.add(key)
            yield key,name


def index_post(db, post, text):
    db.executemany("INSERT OR IGNORE INTO post_topics VALUES(?,?,?)",((post,k,n) for k,n in extract(text)))


def migrate(db):
    # Changes that can revoke access must invalidate hot lists *in the same
    # transaction*. A random stamp also distinguishes a replaced or rolled-back DB.
    db.execute("""CREATE TABLE IF NOT EXISTS trend_access (
                  id INTEGER PRIMARY KEY CHECK(id=1), stamp BLOB NOT NULL)""")
    db.execute("INSERT OR IGNORE INTO trend_access VALUES(1,randomblob(16))")
    for table, changes in (
        ("posts", "update delete"), ("post_topics", "update delete"),
        ("comments", "update delete"), ("users", "delete"),
        ("blocks", "insert update delete"), ("suspensions", "insert update delete"),
    ):
        for change in changes.split():
            guard = ""
            if table == "posts" and change == "update":
                # A new text post also sets review_status to its existing default.
                guard = "WHEN " + " OR ".join(f"NEW.{col} IS NOT OLD.{col}" for col in
                        ("visibility","review_status","author","original","body","created"))
            db.execute(f"""CREATE TRIGGER IF NOT EXISTS trend_{table}_{change}
                           AFTER {change} ON {table} {guard}
                           BEGIN UPDATE trend_access SET stamp=randomblob(16); END""")
    for table, column in (("posts","version"), ("users","name")):
        db.execute(f"""CREATE TRIGGER IF NOT EXISTS trend_{table}_{column}
                       AFTER UPDATE OF {column} ON {table} WHEN NEW.{column} IS NOT OLD.{column}
                       BEGIN UPDATE trend_access SET stamp=randomblob(16); END""")
    if db.execute("SELECT 1 FROM migrations WHERE name='topics_v1'").fetchone():
        return
    db.execute("BEGIN IMMEDIATE")
    try:
        for row in db.execute("SELECT id,body FROM posts WHERE original IS NULL"):
            index_post(db,row["id"],row["body"])
        db.execute("INSERT OR IGNORE INTO migrations VALUES('topics_v1')")
        db.commit()
    except BaseException:
        db.rollback()
        raise


# The read-only HTTP transaction cannot upgrade to a write lock. Keep one
# shared sample per active database in the service process. Posts, comments and
# views are append-only within a permission epoch; votes can be changed in place,
# so freeze their numeric triples too. No post bodies or profiles are copied.
class _Sample:
    def __init__(self, db, stamp, timestamp):
        self.stamp = stamp
        self.updated = timestamp
        self.next_refresh = (timestamp // REFRESH + 1) * REFRESH
        self.bounds = dict(db.execute("""
            SELECT coalesce(max(id),0) AS lastPost,
                (SELECT coalesce(max(id),0) FROM comments) AS lastComment,
                (SELECT coalesce(max(rowid),0) FROM post_views) AS lastView
            FROM posts""").fetchone())
        self.bounds["votes"] = db.execute(f"""
            SELECT json_group_array(json_array(v.target,v.user_id,v.value))
            FROM posts p JOIN post_votes v ON v.target=p.id
            WHERE p.created>=? AND {PUBLIC} AND v.user_id!=p.author""",
            (timestamp-WINDOW,)).fetchone()[0]
        # Follow edges can disappear during the window. Keep numeric IDs for
        # this sample only, limited to authors contributing to the public feed.
        self.following = dict(db.execute(f"""
            SELECT follower,json_group_array(followed) FROM follows
            WHERE followed IN (SELECT p.author FROM posts p WHERE p.created>=? AND {PUBLIC})
            GROUP BY follower""", (timestamp-WINDOW,)))
        self.expires_at = None
        self.results = OrderedDict()
        self.suggestions = OrderedDict()
        self.lock = Lock()


_samples = OrderedDict()
_sample_lock = Lock()


def _sample(db, timestamp):
    path = db.execute("SELECT file FROM pragma_database_list WHERE name='main'").fetchone()[0]
    stamp = db.execute("SELECT stamp FROM trend_access WHERE id=1").fetchone()[0]
    key = path or stamp  # independent in-memory databases have no file name
    with _sample_lock:
        old = _samples.get(key)
        if old is None or old.stamp != stamp or not old.updated <= timestamp < old.next_refresh:
            old = _samples[key] = _Sample(db, stamp, timestamp)
            if len(_samples) > 4:
                _samples.popitem(last=False)
        _samples.move_to_end(key)
        return old


# Rank topic participation, not repeated clicks. Keep raw eligible reaction
# totals for display, but count each user just once per topic for heat and
# once per side for camp support. Both sides can be positive on different posts.
_ELIGIBLE = POST_CTE + f"""
, recent AS (
    SELECT p.id,p.author,p.created,coalesce(p.original,p.id) source,coalesce(o.author,p.author) creator
    FROM readable_posts p LEFT JOIN posts o ON o.id=p.original
    WHERE {PUBLIC} AND p.created>=:cutoff AND p.id<=:lastPost
), tagged AS (
    SELECT p.id,p.created,t.key,min(t.name) name FROM recent p
    JOIN post_topics t ON t.post IN (p.id,p.source) GROUP BY p.id,t.key
), visible_comments AS (
    SELECT c.id,c.post,c.author FROM comments c JOIN recent p ON p.id=c.post
    WHERE c.parent IS NULL AND c.id<=:lastComment AND c.review_status='published' AND c.author NOT IN hidden
    UNION ALL
    SELECT c.id,c.post,c.author FROM comments c JOIN visible_comments v ON v.id=c.parent AND c.post=v.post
    WHERE c.id<=:lastComment AND c.review_status='published' AND c.author NOT IN hidden
), activity(post,actor,points,vote) AS (
    SELECT json_extract(value,'$[0]'),json_extract(value,'$[1]'),6,json_extract(value,'$[2]')
    FROM json_each(:votes)
    UNION ALL SELECT post,author,3,0 FROM visible_comments
    UNION ALL SELECT DISTINCT v.post,v.viewer,1,0 FROM post_views v
        JOIN recent p ON p.id=v.post WHERE v.rowid<=:lastView
), eligible(post,actor,points,vote) AS (
    SELECT id,author,2,0 FROM recent
    UNION ALL
    SELECT a.* FROM activity a JOIN recent p ON p.id=a.post
    WHERE a.actor NOT IN (p.author,p.creator) AND a.actor NOT IN hidden
      AND NOT EXISTS(SELECT 1 FROM blocks b WHERE (b.owner=a.actor AND b.target IN (p.author,p.creator))
                  OR (b.target=a.actor AND b.owner IN (p.author,p.creator)))
)"""

_RANK = _ELIGIBLE + """, participants AS (
    SELECT t.key,e.actor,max(e.points) points,sum(e.vote=1) cats,sum(e.vote=-1) dogs
    FROM tagged t JOIN eligible e ON e.post=t.id GROUP BY t.key,e.actor
), topics AS (
    SELECT key,min(name) name,count(*) total,max(created) latest FROM tagged GROUP BY key
), totals AS (
    SELECT key,sum(points) heat,sum(cats) catLikes,sum(dogs) dogLikes,sum(cats>0) c,sum(dogs>0) d
    FROM participants GROUP BY key
), boards AS (
    SELECT key,'items' board,heat score FROM totals
    UNION ALL SELECT key,'cats',6*c+4*c*c/(c+d) FROM totals WHERE c>0
    UNION ALL SELECT key,'dogs',6*d+4*d*d/(c+d) FROM totals WHERE d>0
), ranked AS (
    SELECT b.board,t.name,t.total,b.score,s.catLikes,s.dogLikes,
           row_number() OVER (PARTITION BY b.board ORDER BY b.score DESC,s.heat DESC,t.latest DESC,b.key) AS position
    FROM boards b JOIN topics t ON t.key=b.key JOIN totals s ON s.key=b.key
)
SELECT * FROM ranked WHERE position<=30 ORDER BY board,position"""


# The public board is shared across unblocked readers. Only the current
# reader's eligible interactions affect the order of their suggestions.
_INTEREST = _ELIGIBLE + """, signals AS (
    SELECT post,CASE points WHEN 6 THEN 5 WHEN 3 THEN 4 WHEN 2 THEN 3 ELSE 2 END weight
    FROM eligible WHERE actor=:me
    UNION ALL
    SELECT id,2 FROM recent WHERE author IN (SELECT value FROM json_each(:following))
), strongest AS (
    SELECT post,max(weight) weight FROM signals GROUP BY post
)
SELECT t.key,sum(s.weight) FROM strongest s JOIN tagged t ON t.id=s.post GROUP BY t.key"""


def _suggestions(db, sample, viewer, items, cutoff):
    if not items:
        return []
    if viewer not in sample.suggestions:
        params = dict(sample.bounds, me=viewer, cutoff=cutoff, following=sample.following.get(viewer, "[]"))
        weights = dict(db.execute(_INTEREST, params))
        # Stable ordering retains original rank for ties and for new readers.
        order = sorted(range(len(items)), key=lambda i: -weights.get(topic_key(items[i]["topic"]), 0))
        sample.suggestions[viewer] = order[:8]
        if len(sample.suggestions) > 256:
            sample.suggestions.popitem(last=False)
    sample.suggestions.move_to_end(viewer)
    return [items[index].copy() for index in sample.suggestions[viewer]]


# The two post boards share the topic snapshot and its permission checks.
# Rank originals once regardless of how many topics or reposts they have.
_POST_RANK = _ELIGIBLE + """, distinct_actors AS (
    SELECT e.post,e.actor,max(e.points) points,max(e.vote=1) cat,max(e.vote=-1) dog
    FROM eligible e JOIN recent p ON e.post=p.id AND p.id=p.source
    GROUP BY e.post,e.actor
), totals AS (
    SELECT post,sum(points) heat,sum(cat) cats,sum(dog) dogs FROM distinct_actors GROUP BY post
), ranked AS (
    SELECT t.*,row_number() OVER (PARTITION BY p.kind ORDER BY t.heat DESC,p.created DESC,p.id DESC) AS position
    FROM totals t JOIN posts p ON p.id=t.post
)
SELECT t.*,p.kind,u.name,p.article_title,substr(trim(p.body),1,120) body,
       a.id asset,a.mime,a.preview IS NOT NULL thumb,
       EXISTS(SELECT 1 FROM images i WHERE i.post=t.post) legacy_image,
       EXISTS(SELECT 1 FROM video_posts v WHERE v.post=t.post) legacy_video
FROM ranked t JOIN posts p ON p.id=t.post JOIN users u ON u.id=p.author
LEFT JOIN post_attachments a ON a.post=t.post AND a.position=0
WHERE t.position<=30 ORDER BY p.kind,t.position"""


def post_entry(row):
    summary = row["body"].split("\n", 1)[0].strip()
    if len(summary)>32:
        summary = summary[:32].rstrip()+"…"
    mime = row["mime"] or ""
    if not summary:
        summary = "视频动态" if mime.startswith("video/") or row["legacy_video"] else "图片动态"
    entry = {"postId":str(row["post"]), "authorName":row["name"], "title":row["article_title"] or summary,
             "score":row["heat"], "catLikes":row["cats"], "dogLikes":row["dogs"]}
    if row["kind"]=="long":
        base = "/v1/media/" + str(row["post"])
        if mime.startswith("image/"):
            entry["coverPath"] = base+"/items/"+str(row["asset"])+("/thumbnail" if row["thumb"] else "")
        elif row["legacy_image"]:
            entry["coverPath"] = base
    return entry


def access_stamp(db):
    # Revision probes use this separately from timeline writes. An unmodified
    # stamp never extends a board past nextRefreshAt.
    return db.execute("SELECT stamp FROM trend_access WHERE id=1").fetchone()[0].hex()


def rankings(db, viewer):
    timestamp = now()
    sample = _sample(db, timestamp)
    # The public-only projection is identical for readers with no blocks.
    # A reader affected by blocks gets a separate permission-filtered projection.
    has_blocks = db.execute("SELECT 1 FROM blocks WHERE owner=? OR target=? LIMIT 1",
                            (viewer,viewer)).fetchone()
    audience = viewer if has_blocks else -1
    with sample.lock:
        # Topic drill-down is a rolling seven-day query. Drop expiring posts
        # immediately without admitting any new activity before the next tick.
        if sample.expires_at is None or timestamp >= sample.expires_at:
            first = db.execute("SELECT min(created) FROM posts WHERE created>=? AND id<=?",
                               (timestamp-WINDOW,sample.bounds["lastPost"])).fetchone()[0]
            sample.expires_at = first+WINDOW+1 if first is not None else sample.next_refresh
            sample.results.clear()
            sample.suggestions.clear()
        if audience not in sample.results:
            boards = {"items":[], "cats":[], "dogs":[], "shortPosts":[], "longPosts":[]}
            params = dict(sample.bounds, me=audience, cutoff=timestamp-WINDOW)
            for r in db.execute(_POST_RANK, params):
                boards["longPosts" if r["kind"]=="long" else "shortPosts"].append(post_entry(r))
            for r in db.execute(_RANK, params):
                boards[r["board"]].append({"topic":r["name"],"postCount":r["total"],"score":r["score"],
                                            "catLikes":r["catLikes"],"dogLikes":r["dogLikes"]})
            sample.results[audience] = boards
            if len(sample.results) > 64:
                sample.results.popitem(last=False)
        sample.results.move_to_end(audience)
        boards = deepcopy(sample.results[audience])
        boards["searchSuggestions"] = _suggestions(db, sample, viewer, boards["items"], timestamp-WINDOW)
        return {**boards,"updatedAt":sample.updated,
                "nextRefreshAt":sample.next_refresh,"serverTime":timestamp,"trendAccess":sample.stamp.hex()}
