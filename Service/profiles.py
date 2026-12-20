"""Viewer-specific public profile projection. Never include private posts or private originals."""
import base64
from io import BytesIO
import re
import secrets
import unicodedata
from urllib.parse import urlsplit

from follows import relationship
from media import decode
from media_privacy import distributable, PrivacyUnavailable

from storage import (ApiError, bad, text_value, POST_CTE, fetch_post, missing, now, page, page_options, post_json, revision,
                     scoped_comments, select_posts, user_json)


PUBLICATION_FILTER = """
p.author=:author AND p.visibility='public' AND p.review_status='published'
AND (p.original IS NULL OR EXISTS (SELECT 1 FROM posts o WHERE o.id=p.original AND o.visibility='public' AND o.review_status='published'))
"""
AUTHOR_POSTS_CTE = POST_CTE+", author_posts AS (SELECT p.* FROM readable_posts p WHERE "+PUBLICATION_FILTER+")"


def migrate(db):
    columns = {r[1] for r in db.execute("PRAGMA table_info(users)")}
    if "name_key" not in columns:
        db.execute("ALTER TABLE users ADD COLUMN name_key TEXT")
    for field in ("city", "website", "avatar"):
        if field not in columns:
            db.execute(f"ALTER TABLE users ADD COLUMN {field} TEXT NOT NULL DEFAULT ''")
    reports = {r[1] for r in db.execute("PRAGMA table_info(profile_reports)")}
    for field in ("reported_city", "reported_website", "reported_avatar_digest"):
        if field not in reports:
            db.execute(f"ALTER TABLE profile_reports ADD COLUMN {field} TEXT")
    # Grandfather pre-existing collisions without rewriting anyone's display name.
    pending = db.execute("SELECT id,name FROM users WHERE name_key IS NULL").fetchall()
    db.executemany("UPDATE users SET name_key=? WHERE id=?",
                   ((" ".join(r["name"].split()).lower(),r["id"]) for r in pending))
    db.execute("CREATE INDEX IF NOT EXISTS users_nickname ON users(name_key)")


def single_line(value):
    if not isinstance(value,str) or any(unicodedata.category(c) in ("Cc","Cs","Cf","Zl","Zp") for c in value):
        bad("请使用单行文字，不要输入控制字符。")
    return value.strip()


def validate_name(value):
    name = " ".join(single_line(value).split())
    if not 1 <= len(name) <= 40 or any(c in name for c in ".#$[]/"):
        bad("昵称须为 1 至 40 个字符，不能含有 . # $ [ ] /。")
    return text_value({"name":name},"name",40,check_content=True)


def available_name(db, name, owner=None):
    return db.execute("SELECT 1 FROM users WHERE name_key=? AND id IS NOT ? LIMIT 1",
                      (name.lower(),owner)).fetchone() is None


def check_name(db, name, owner=None):
    # Both registration and edits hold the HTTP handler's BEGIN IMMEDIATE lock
    # until the checked value is written. The earlier availability read is advisory.
    if not available_name(db,name,owner):
        raise ApiError(409,"nickname_taken","这个昵称已有人使用，请换一个。")


def website_url(value):
    url = single_line(value)
    if not url: return ""
    try:
        parts = urlsplit(url)
        valid = (len(url) <= 200 and parts.scheme == "https" and parts.hostname
                 and parts.username is None and parts.password is None
                 and parts.port != 0 and not parts.netloc.endswith(":")
                 and not any(c.isspace() or c == "\\" for c in url))
    except ValueError:
        valid = False
    if not valid:
        bad("请填写完整的 HTTPS 网址，最多 200 个字符。")
    return text_value({"website":url},"website",200,check_content=True)


def validate_avatar(value):
    """Accept one built-in portrait or the final crop. Never store a source photo."""
    if not isinstance(value, str):
        bad("头像格式无效。")
    if value == "" or re.fullmatch(r"(?:cat|dog)_(?:0[1-9]|10)", value):
        return value
    if not value.startswith("jpeg:"):
        bad("请选择默认头像或上传裁剪后的照片。")
    encoded = value[5:]
    data = decode({"avatar": encoded}, "avatar", 49152)
    if base64.b64encode(data).decode("ascii") != encoded:
        bad("头像编码无效。")
    try:
        import av
        from PIL import Image
    except ImportError:
        raise ApiError(503, "media_unavailable", "头像处理暂不可用，请稍后重试。")
    try:
        with Image.open(BytesIO(data), formats=["JPEG"]) as picture:
            if picture.size != (256, 256) or picture.format != "JPEG":
                bad("头像必须为 256 × 256 的 JPEG 图片。")
        if distributable(data, "image/jpeg") != data:
            bad("头像含有附加信息，请重新裁剪后上传。")
        # Pillow's JPEG reader can fill in a missing scan when a truncated
        # stream still has an end marker. Require a complete bounded decode.
        codec = av.CodecContext.create("mjpeg", "r")
        codec.options = {"max_pixels":"65536", "threads":"1", "err_detect":"explode+bitstream+buffer"}
        frames = codec.decode(av.Packet(data))
        if len(frames) != 1 or frames[0].is_corrupt or (frames[0].width,frames[0].height) != (256,256):
            bad("头像文件无效，请重新选择照片。")
    except PrivacyUnavailable:
        raise ApiError(503, "media_unavailable", "头像处理暂不可用，请稍后重试。")
    except (av.error.FFmpegError, OSError, ValueError, SyntaxError, Image.DecompressionBombError):
        bad("头像文件无效，请重新选择照片。")
    return value


def edit_profile(db, owner, body):
    if not body or set(body) - {"name","bio","city","website","avatar"}:
        bad("只能修改头像、昵称、简介、所在城市和个人网站。")
    current = db.execute("SELECT * FROM users WHERE id=?",(owner,)).fetchone()
    name = current["name"]
    if "name" in body and body["name"] != name:
        name = validate_name(body["name"])
        check_name(db,name,owner)
    bio = text_value(body,"bio",300,0,True) if "bio" in body else current["bio"]
    city = text_value({"city":single_line(body["city"])},"city",60,0,True) if "city" in body else current["city"]
    website = website_url(body["website"]) if "website" in body else current["website"]
    avatar = validate_avatar(body["avatar"]) if "avatar" in body else current["avatar"]
    key = " ".join(name.split()).lower()
    db.execute("UPDATE users SET name=?,name_key=?,bio=?,city=?,website=?,avatar=? WHERE id=?",
               (name,key,bio,city,website,avatar,owner))


def require_context(db, viewer, author, post):
    source = fetch_post(db,viewer,post)
    if source["author"] == author:
        return
    participant = db.execute(POST_CTE+scoped_comments("c.post=:post")+
                             " SELECT 1 FROM readable_comments WHERE post=:post AND author=:author LIMIT 1",
                             {"me":viewer,"post":post,"author":author}).fetchone()
    if participant is None:
        missing()


def summary(db, viewer, author):
    args = {"me":viewer,"author":author}
    counts = db.execute(AUTHOR_POSTS_CTE+"""
        SELECT count(*) total,count(original) reposts,max(created) latest FROM author_posts""",args).fetchone()
    publication = {"postCount":counts["total"],"originalCount":counts["total"]-counts["reposts"],
                   "repostCount":counts["reposts"],"lastPublishedAt":counts["latest"]}
    return {**relationship(db,viewer,author),"publication":publication,"score":score(db,viewer,author),"revision":revision(db)}


def own_profile(db, row):
    link = db.execute("SELECT token FROM profile_links WHERE owner=?",(row["id"],)).fetchone()
    return {**user_json(row),"profileLink":link["token"] if link else None,**summary(db,row["id"],row["id"]),
            "petAffinity":pet_affinity(db,row["id"])}


def public_profile(db, viewer, author):
    row = db.execute("SELECT * FROM users WHERE id=?",(author,)).fetchone()
    if row is None:
        missing()
    return {"id":str(author),"name":row["name"],"bio":row["bio"],"city":row["city"],"website":row["website"],
            **({"avatar":row["avatar"]} if row["avatar"] else {}),
            **summary(db,viewer,author)}


def public_posts(db, viewer, author, query):
    cursor,limit = page_options(query)
    args = {"me":viewer,"author":author,"n":limit+1}
    selection = "WHERE "+PUBLICATION_FILTER
    if cursor is not None:
        selection += " AND p.id<:cursor"
        args["cursor"] = cursor
    rows = db.execute(select_posts(selection+" ORDER BY p.id DESC LIMIT :n")+" ORDER BY p.id DESC",args).fetchall()
    return {**page(rows,limit,post_json),"revision":revision(db)}


def enable_link(db, owner):
    db.execute("INSERT OR IGNORE INTO profile_links(owner,token) VALUES(?,?)",(owner,secrets.token_urlsafe(32)))
    return {"token":db.execute("SELECT token FROM profile_links WHERE owner=?",(owner,)).fetchone()[0]}


def linked_author(db, viewer, token):
    row = db.execute("SELECT owner FROM profile_links WHERE token=? AND owner NOT IN (SELECT user_id FROM suspensions) "
                     "AND NOT EXISTS(SELECT 1 FROM blocks b WHERE (b.owner=? AND b.target=profile_links.owner) "
                     "OR (b.target=? AND b.owner=profile_links.owner))",(token,viewer,viewer)).fetchone()
    if row is None:
        missing()
    return row["owner"]


def record_view(db, viewer, post):
    # Caller may only submit an actual detail ID. Actor, UTC day and scope are server-derived.
    row = db.execute(POST_CTE+""" SELECT p.author,p.visibility,o.visibility AS original_scope,o.author AS source_author
        FROM readable_posts p LEFT JOIN posts o ON o.id=p.original WHERE p.id=:post""",
        {"me":viewer,"post":post}).fetchone()
    if row is None:
        missing()
    if viewer not in (row["author"],row["source_author"]) and row["visibility"]=="public" and row["original_scope"] in (None,"public"):
        db.execute("INSERT OR IGNORE INTO post_views VALUES(?,?,?)",(post,viewer,now()//86400))


def affinity_result(cats, samples):
    # Round half up once. The classification must agree with the displayed percentages.
    cat = (200*cats + samples)//(2*samples) if samples else 50
    camp = "exploring" if samples < 3 else "cat" if cat > 55 else "dog" if cat < 45 else "balanced"
    return {"cat":cat,"dog":100-cat,"samples":samples,"camp":camp}


def pet_affinity(db, owner):
    """Private, derived only from the owner's own activity. Never store a selected camp."""
    today = now()//86400
    # Limit the ancestry walk to comments the owner wrote or reacted to recently.
    # Comments blocked at any depth and pending voice comments must stay out.
    # A comment like is directed at its writer, including on the owner's own posts.
    row = db.execute(POST_CTE+"""
      , my_comments(id,post,author,parent,review_status,kind,day,cat) AS (
        SELECT id,post,author,parent,review_status,'comment',created/86400,0 FROM comments
          WHERE author=:me AND created>=:start AND created<:end
        UNION ALL
        SELECT c.id,c.post,c.author,c.parent,c.review_status,'comment_like',NULL,v.value=1
          FROM comment_votes v JOIN comments c ON c.id=v.target
          WHERE v.user_id=:me AND v.changed_at>=:start AND v.changed_at<:end AND c.author!=:me
      ), ancestors(id,author,parent,review_status) AS (
        SELECT id,author,parent,review_status FROM my_comments
        UNION ALL
        SELECT a.id,c.author,c.parent,c.review_status FROM ancestors a JOIN comments c ON c.id=a.parent
      ), activity(post,kind,target,day,cat) AS (
        SELECT id,'publish',NULL,NULL,original IS NULL FROM posts
          WHERE author=:me AND created>=:start AND created<:end
        UNION ALL
        SELECT post,'view',NULL,day,1 FROM post_views
          WHERE viewer=:me AND day BETWEEN :first AND :today
        UNION ALL
        SELECT target,'post_like',target,NULL,value=1 FROM post_votes
          WHERE user_id=:me AND changed_at>=:start AND changed_at<:end
        UNION ALL
        SELECT post,kind,CASE WHEN kind='comment_like' THEN id END,day,cat FROM my_comments
          WHERE id NOT IN (SELECT id FROM ancestors WHERE author IN hidden OR review_status!='published')
      ), samples AS (
        -- Collapse views/comments on several copies of a work by original and day,
        -- reposts by original, and likes by their distinct current target.
        SELECT DISTINCT coalesce(p.original,p.id),a.kind,a.target,a.day,a.cat FROM activity a
          JOIN readable_posts p ON p.id=a.post LEFT JOIN posts o ON o.id=p.original
          WHERE p.visibility='public' AND p.review_status='published'
            AND (p.original IS NULL OR (o.visibility='public' AND o.review_status='published'))
            AND (a.kind='comment_like' OR (
              (a.kind='publish' OR p.author!=:me) AND (o.author IS NULL OR o.author!=:me)))
      ) SELECT count(*) samples,coalesce(sum(cat),0) cats FROM samples
      """,{"me":owner,"today":today,"first":today-29,"start":(today-29)*86400,"end":(today+1)*86400}).fetchone()
    return affinity_result(row["cats"],row["samples"])


def score(db, viewer, author):
    # Apply both the audience's and subject's permissions before aggregating.
    # Raw reader IDs never leave the local service. All day buckets are server UTC.
    today = now()//86400
    row = db.execute(POST_CTE+"""
      , subject_hidden(id) AS (
        SELECT target FROM blocks WHERE owner=:author UNION SELECT owner FROM blocks WHERE target=:author
      ), eligible_posts AS (
        SELECT p.id,p.author,o.author AS source_author FROM readable_posts p LEFT JOIN posts o ON o.id=p.original
        WHERE p.visibility='public' AND p.review_status='published' AND (p.original IS NULL OR (o.visibility='public' AND o.review_status='published'))
          AND p.author NOT IN subject_hidden AND (o.id IS NULL OR o.author NOT IN subject_hidden)
      ), relevant_posts AS (
        SELECT id FROM posts WHERE author=:author
        UNION SELECT post FROM post_views WHERE viewer=:author AND day BETWEEN :first AND :today
        UNION SELECT target FROM post_votes WHERE user_id=:author AND changed_at>=:start AND changed_at<:end
        UNION SELECT post FROM comments WHERE author=:author AND created>=:start AND created<:end
      ), valid_posts AS (
        SELECT p.* FROM eligible_posts p JOIN relevant_posts r ON r.id=p.id
      ), recent_comments AS (
        SELECT c.id,c.post,c.author,c.created,c.parent,c.review_status FROM comments c JOIN valid_posts p ON p.id=c.post
        WHERE (p.author=:author OR c.author=:author) AND c.created>=:start AND c.created<:end
      ), comment_ancestors(comment,author,parent,review_status) AS (
        SELECT id,author,parent,review_status FROM recent_comments
        UNION ALL
        SELECT a.comment,parent.author,parent.parent,parent.review_status FROM comment_ancestors a JOIN comments parent ON parent.id=a.parent
      ), hidden_replies(id) AS (
        SELECT comment FROM comment_ancestors WHERE author IN hidden OR author IN subject_hidden OR review_status!='published'
      ), events(post,actor,day,kind) AS (
        SELECT v.post,v.viewer,v.day,'view' FROM post_views v JOIN valid_posts p ON p.id=v.post
          WHERE v.day BETWEEN :first AND :today
        UNION ALL
        SELECT v.target,v.user_id,v.changed_at/86400,'like'
          FROM post_votes v JOIN valid_posts p ON p.id=v.target WHERE v.changed_at>=:start AND v.changed_at<:end
        UNION ALL
        SELECT c.post,c.author,c.created/86400,'comment' FROM recent_comments c
          WHERE c.id NOT IN hidden_replies GROUP BY c.post,c.author,c.created/86400
      ), daily AS (
        SELECT day,count(*) samples,sum(CASE
          WHEN kind='comment' OR (p.author=:author AND kind='like') THEN 2 ELSE 1 END) points
        FROM events e JOIN valid_posts p ON p.id=e.post
        WHERE (e.actor=:author OR p.author=:author) AND e.actor!=p.author AND (p.source_author IS NULL OR e.actor!=p.source_author)
          AND e.actor NOT IN hidden AND e.actor NOT IN subject_hidden
          AND NOT EXISTS(SELECT 1 FROM blocks b WHERE (b.owner=e.actor AND b.target IN (p.author,p.source_author))
                                         OR (b.target=e.actor AND b.owner IN (p.author,p.source_author)))
        GROUP BY day
      ) SELECT coalesce(sum(samples),0) AS samples,coalesce(sum(min(10,points)),0) AS points FROM daily
      """,{"me":viewer,"author":author,"today":today,"first":today-29,"start":(today-29)*86400,"end":(today+1)*86400}).fetchone()
    return {"value":min(100,row["points"]) if row["samples"] else None,"maximum":100,"sampleCount":row["samples"],
            "description":"近 30 个 UTC 自然日的公开互动。有效阅读或被阅读各 1 分。猫猫赞和狗狗赞同分，"
                          "给贴文点赞 1 分，收到贴文赞 2 分。参与或收到评论 2 分。阅读和评论按人、帖、日去重。"
                          "每天最多 10 分，总分最多 100。"}
