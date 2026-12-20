"""Private, directional relationships. All caller IDs are session-derived."""
import re
import unicodedata

from storage import bad, missing, now, oid, page, revision, text_value


# Suppressed accounts must not contribute to a visitor's counts or lists.
HIDDEN = """WITH hidden(id) AS (
    SELECT target FROM blocks WHERE owner=:me
    UNION SELECT owner FROM blocks WHERE target=:me
    UNION SELECT user_id FROM suspensions
) """


def relationship(db, viewer, author):
    row = db.execute(HIDDEN + """
        SELECT
          (SELECT count(*) FROM follows WHERE follower=:author AND followed NOT IN hidden) following_count,
          (SELECT count(*) FROM follows WHERE followed=:author AND follower NOT IN hidden) follower_count,
          EXISTS(SELECT 1 FROM follows WHERE follower=:me AND followed=:author) following,
          EXISTS(SELECT 1 FROM follows WHERE followed=:me AND follower=:author) follows_me
        """, {"me":viewer,"author":author}).fetchone()
    return {"followingCount":row["following_count"],"followerCount":row["follower_count"],
            "isFollowing":bool(row["following"]),"followsMe":bool(row["follows_me"])}


def require_related(db, viewer, author):
    if not db.execute(HIDDEN + """
        SELECT 1 FROM follows WHERE :author NOT IN hidden AND
        ((follower=:me AND followed=:author) OR (follower=:author AND followed=:me)) LIMIT 1
        """, {"me":viewer,"author":author}).fetchone():
        missing()


def require_source(db, viewer, author, source):
    from profiles import linked_author, require_context
    if not source:
        require_related(db, viewer, author)
    elif set(source)=={"postId"}:
        require_context(db, viewer, author, oid(source["postId"]))
    elif set(source)=={"profileToken"}:
        if linked_author(db, viewer, text_value(source,"profileToken",43)) != author:
            missing()
    else:
        bad("请选择一个可见的主页来源。")


def set_following(db, viewer, author, enabled, body):
    if author==viewer:
        bad("无法关注自己。")
    if enabled:
        require_source(db, viewer, author, body)
        db.execute("INSERT OR IGNORE INTO follows(follower,followed,created) VALUES(?,?,?)",
                   (viewer,author,now()))
    else:
        if body:
            bad("取消关注时无需附加数据。")
        # Removing an edge must not be usable to enumerate arbitrary user IDs.
        require_related(db,viewer,author)
        db.execute("DELETE FROM follows WHERE follower=? AND followed=?", (viewer,author))
    return {**relationship(db,viewer,author),"revision":revision(db)}


def _fold(value):
    return unicodedata.normalize("NFKC",value).casefold().strip()


def connections(db, viewer, outgoing, query):
    if set(query)-{"limit","cursor","q"}:
        bad("关注列表参数无效。")
    raw = query.get("limit","100")
    if not re.fullmatch(r"[1-9][0-9]?|100",raw):
        bad("每页数量须在 1 到 100 之间。")
    limit = int(raw)
    term = _fold(text_value(query,"q",100,0)) if "q" in query else ""
    cursor = oid(query["cursor"]) if "cursor" in query else 0
    owner, peer = ("follower","followed") if outgoing else ("followed","follower")
    # ID pagination is stable across renames. Clients collate the complete set
    # using their native Chinese transliterator and locale-aware alphabet index.
    db.create_function("fold_name",1,_fold,deterministic=True)
    rows = db.execute(HIDDEN + f"""
        SELECT u.id,u.name,u.bio,u.avatar,
            EXISTS(SELECT 1 FROM follows WHERE follower=:me AND followed=u.id) following,
            EXISTS(SELECT 1 FROM follows WHERE followed=:me AND follower=u.id) follows_me
          FROM follows f JOIN users u ON f.{peer}=u.id
         WHERE f.{owner}=:me AND f.{peer}>:cursor AND u.id NOT IN hidden
           AND (:q='' OR instr(fold_name(u.name),:q)>0 OR instr(cast(u.id AS TEXT),:q)>0)
         ORDER BY f.{peer} LIMIT :n""",
        {"me":viewer,"cursor":cursor,"q":term,"n":limit+1}).fetchall()
    def item(row):
        return {"id":str(row["id"]),"name":row["name"],"bio":row["bio"],
                **({"avatar":row["avatar"]} if row["avatar"] else {}),
                "isFollowing":bool(row["following"]),"followsMe":bool(row["follows_me"])}
    return {**page(rows,limit,item),"revision":revision(db)}
