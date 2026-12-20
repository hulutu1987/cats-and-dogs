"""Isolated mobile development store. Connections are request-local."""
import base64
import binascii
import hashlib
import hmac
import os
from pathlib import Path
import re
import secrets
import sqlite3
import struct
import time
import unicodedata
import zlib

from previews import thumbnail


AGREEMENT_VERSIONS = {"termsVersion": "2026-12-17.3", "privacyVersion": "2026-12-17.3"}


class ApiError(Exception):
    def __init__(self, status, code, message, *, attachment_index=None):
        self.attachment_index = attachment_index
        super().__init__(message)
        self.status, self.code, self.message = status, code, message


def bad(message):
    raise ApiError(400, "invalid_request", message)


def missing():
    raise ApiError(404, "unavailable", "内容不存在或已不可见。")


def unauthorized():
    raise ApiError(401, "unauthorized", "登录已失效，请重新登录。")


def connect(path):
    conn = sqlite3.connect(path, timeout=10, isolation_level=None)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys=ON")
    return conn


def service_environment(db):
    return db.execute("SELECT environment FROM service_environment WHERE id=1").fetchone()[0]


def initialize(path, environment="development"):
    if environment not in ("development", "production"):
        raise ValueError("未知服务环境。")
    conn = connect(path)
    try:
        # Preserve older databases and their original environment boundary.
        # Never allow an old sandbox or test database to become a live account store.
        tables = {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        for table in ("service_environment", "wallet_store"):
            if table in tables:
                role = conn.execute(f"SELECT environment FROM {table} WHERE id=1").fetchone()
                if role:
                    if role[0] != environment: raise ValueError("该数据库属于不同的服务环境。")
                    break
        else:
            if environment == "production" and "users" in tables and conn.execute("SELECT 1 FROM users LIMIT 1").fetchone():
                raise ValueError("未标明环境的现有账号库不可作为正式数据库。")
        conn.execute("PRAGMA journal_mode=WAL")
        conn.executescript(Path(__file__).with_name("schema.sql").read_text())
        # Older rows did not record vote time. Recover only dates proven by a
        # matching interaction notification; undated synthetic votes still count in visible totals.
        conn.execute("BEGIN IMMEDIATE")
        try:
            conn.execute("INSERT OR IGNORE INTO service_environment VALUES(1,?)",(environment,))
            if service_environment(conn) != environment:
                raise ValueError("该数据库属于不同的服务环境。")
            from profiles import migrate as migrate_profiles
            migrate_profiles(conn)
            from moderation import upgrade
            upgrade(conn)
            from editor import migrate as migrate_editions
            migrate_editions(conn)
            labels_upgraded = "inspection" not in {r["name"] for r in conn.execute("PRAGMA table_info(media_labels)")}
            if labels_upgraded:
                conn.execute("ALTER TABLE media_labels ADD COLUMN inspection TEXT NOT NULL DEFAULT 'untested'")
                conn.execute("""UPDATE media_labels SET inspection=CASE label WHEN 'ai_generated' THEN 'declared'
                                WHEN 'likely_ai' THEN 'vision_v1' ELSE 'untested' END""")
            if labels_upgraded or not conn.execute("SELECT 1 FROM migrations WHERE name='media_inspection_v1'").fetchone():
                conn.execute("INSERT OR IGNORE INTO media_labels(post) SELECT post FROM images UNION SELECT post FROM video_posts")
                conn.execute("INSERT OR IGNORE INTO migrations VALUES('media_inspection_v1')")
            if not conn.execute("SELECT 1 FROM migrations WHERE name='declared_sources_v1'").fetchone():
                if conn.execute("""SELECT 1 FROM media_labels WHERE label='likely_ai'
                                  UNION ALL SELECT 1 FROM post_attachments WHERE label='likely_ai' LIMIT 1""").fetchone():
                    conn.execute("UPDATE state SET revision=revision+1 WHERE id=1")
                conn.execute("INSERT INTO migrations VALUES('declared_sources_v1')")
            if "changed_at" not in {r["name"] for r in conn.execute("PRAGMA table_info(post_votes)")}:
                conn.execute("ALTER TABLE post_votes ADD COLUMN changed_at INTEGER")
            if not conn.execute("SELECT 1 FROM migrations WHERE name='vote_times_v1'").fetchone():
                conn.execute("""UPDATE post_votes SET changed_at=(
                    SELECT max(n.created) FROM notifications n WHERE n.post=post_votes.target AND n.actor=post_votes.user_id
                    AND n.comment IS NULL AND n.kind=CASE post_votes.value WHEN 1 THEN 'like' ELSE 'dislike' END)
                    WHERE changed_at IS NULL""")
                conn.execute("INSERT INTO migrations VALUES('vote_times_v1')")
            if "changed_at" not in {r["name"] for r in conn.execute("PRAGMA table_info(comment_votes)")}:
                conn.execute("ALTER TABLE comment_votes ADD COLUMN changed_at INTEGER")
                # Reuse only timestamps backed by a matching notification. Untimed
                # likes still display, but cannot become new activity on upgrade.
                conn.execute("""UPDATE comment_votes AS v SET changed_at=n.changed_at FROM (
                    SELECT comment,actor,kind,max(created) changed_at FROM notifications
                    WHERE comment IS NOT NULL AND kind IN ('like','dislike')
                    GROUP BY comment,actor,kind) n
                    WHERE n.comment=v.target AND n.actor=v.user_id
                    AND n.kind=CASE v.value WHEN 1 THEN 'like' ELSE 'dislike' END""")
            conn.commit()
        except BaseException:
            conn.rollback()
            raise
        conn.execute("CREATE INDEX IF NOT EXISTS media_inspection ON media_labels(inspection,post)")
        conn.execute("CREATE INDEX IF NOT EXISTS vote_post_time ON post_votes(target,changed_at,user_id)")
        conn.execute("CREATE INDEX IF NOT EXISTS vote_participant ON post_votes(user_id,changed_at,target)")
        conn.execute("CREATE INDEX IF NOT EXISTS comment_vote_participant ON comment_votes(user_id,changed_at,target)")
        conn.execute("DELETE FROM post_views WHERE day<?",(now()//86400-29,))
        from trends import migrate as migrate_topics
        migrate_topics(conn)
        # Backfill old local data once; NULL means both surfaces reuse the original.
        for image in conn.execute("SELECT i.* FROM images i LEFT JOIN thumbnails t ON t.post=i.post WHERE t.post IS NULL"):
            conn.execute("INSERT OR IGNORE INTO thumbnails(post,data) VALUES(?,?)",
                         (image["post"],thumbnail(image["data"],image["mime"])))
        from media_privacy import migrate as migrate_media_privacy
        migrate_media_privacy(conn)
        for table in ("users", "posts", "comments", "blocks", "follows", "post_votes", "comment_votes", "profile_links"):
            for event in ("insert", "delete", "update"):
                conn.execute(f"CREATE TRIGGER IF NOT EXISTS rev_{table}_{event} AFTER {event} ON {table} "
                             "BEGIN UPDATE state SET revision=revision+1 WHERE id=1; END")
    finally:
        conn.close()


def now():
    return int(time.time())


def revision(db):
    return db.execute("SELECT revision FROM state WHERE id=1").fetchone()[0]


def text_value(body, key, maximum, minimum=1, check_content=False):
    value = body.get(key)
    if not isinstance(value, str):
        bad("请检查提交的文字。")
    value = value.strip()
    if not minimum <= len(value) <= maximum or any(ord(c) < 32 and c not in "\r\n\t" for c in value):
        bad("文字长度或格式不符合要求。")
    if check_content:
        norm = unicodedata.normalize("NFKC", value).casefold()
        compact = "".join(char for char in norm if char.isalnum())
        if any(term in compact for term in (
                "代办假证","刷单返利","博彩开户","开盒住址","开盒地址","人肉住址","我要杀了你","我要杀你",
                "儿童色情","兒童色情","未成年裸照","散布私密照","裸照勒索","博彩開戶","我要殺了你",
                )) or re.search(
                    r"\b(?:kill[\W_]*yourself|i[\W_]*will[\W_]*(?:kill|rape)[\W_]*you|"
                    r"child[\W_]*porn(?:ography)?|leak[\W_]*your[\W_]*nudes|doxx?[\W_]*your[\W_]*address)\b",
                    "".join(c for c in norm if unicodedata.category(c)!="Cf")):
            raise ApiError(422, "content_filtered", "内容未通过社区规则检查，请修改后再试。")
    return value


def oid(value):
    if not isinstance(value, str) or not re.fullmatch(r"[1-9][0-9]{0,17}", value):
        bad("资源编号无效。")
    return int(value)


def page_options(query):
    cursor = oid(query["cursor"]) if "cursor" in query else None
    raw = query.get("limit", "20")
    if not re.fullmatch(r"[0-9]{1,2}", raw) or not 1 <= int(raw) <= 50:
        bad("每页数量须在 1 到 50 之间。")
    return cursor, int(raw)


def page(rows, limit, serialize):
    more = len(rows) > limit
    rows = rows[:limit]
    return {"items": [serialize(r) for r in rows], "nextCursor": str(rows[-1]["id"]) if more else None}


def digest(text):
    return hashlib.sha256(text.encode()).hexdigest()


def validate_password(body):
    value = body.get("password")
    if not isinstance(value, str) or not 8 <= len(value) <= 128:
        bad("密码长度须为 8 至 128 个字符。")
    return value


def password_hash(password, salt=None):
    salt = salt or os.urandom(16).hex()
    hashed = hashlib.pbkdf2_hmac("sha256", password.encode(), bytes.fromhex(salt), 600_000)
    return salt + ":" + hashed.hex()


def password_matches(password, encoded):
    return hmac.compare_digest(password_hash(password, encoded.split(":")[0]), encoded)


def email_from(body):
    email = text_value(body, "email", 254).casefold()
    if not re.fullmatch(r"[^\s@]+@[^\s@]+\.[^\s@]+", email):
        bad("请输入有效的邮箱地址。")
    return email


def media_from(body):
    value = body.get("imageBase64")
    if value is None:
        return None
    if not isinstance(value, str) or len(value) > 5592408:
        bad("图片须为 4 MiB 以内的 JPEG 或 PNG。")
    try:
        data = base64.b64decode(value, validate=True)
    except (ValueError, binascii.Error):
        bad("图片编码无效。")
    if len(data) > 4 * 1024 * 1024:
        bad("图片超过 4 MiB。")
    if data.startswith(b"\x89PNG\r\n\x1a\n") and len(data) >= 45 and data[12:16] == b"IHDR" and data[-8:-4] == b"IEND":
        offset,has_data = 8,False
        while offset+12<=len(data):
            length = int.from_bytes(data[offset:offset+4],"big")
            end = offset+8+length
            if end+4>len(data) or zlib.crc32(memoryview(data)[offset+4:end])!=int.from_bytes(data[end:end+4],"big"):
                bad("PNG 图片数据不完整。")
            kind = data[offset+4:offset+8]
            if kind==b"IDAT" and length:
                has_data = True
            if kind==b"IEND" and (length or end+4!=len(data)):
                bad("PNG 图片格式无效。")
            offset = end+4
        if not has_data or offset!=len(data):
            bad("PNG 图片缺少像素数据。")
        width, height = struct.unpack(">II", data[16:24])
        mime = "image/png"
    elif data.startswith(b"\xff\xd8") and data.endswith(b"\xff\xd9"):
        # Stop at the first frame header before compressed scan data.
        offset, width, height = 2, 0, 0
        while offset + 4 <= len(data) and data[offset] == 255:
            if data[offset+1] == 255:
                offset += 1
                continue
            marker = data[offset+1]
            length = int.from_bytes(data[offset+2:offset+4], "big")
            if length < 2 or offset + 2 + length > len(data) or marker == 0xDA:
                break
            if marker in (0xC0, 0xC1, 0xC2) and length >= 8:
                height, width = struct.unpack(">HH", data[offset+5:offset+9])
                break
            offset += 2 + length
        mime = "image/jpeg"
    else:
        bad("图片格式须为 JPEG 或 PNG。")
    if not width or not height or max(width,height) > 8192 or width * height > 24_000_000:
        bad("图片尺寸无效或过大，请缩小后重试。")
    return mime, data


def user_json(row):
    return {"id":str(row["id"]), "name":row["name"], "bio":row["bio"], "city":row["city"],
            **({"avatar":row["avatar"]} if row["avatar"] else {}),
            "website":row["website"], "email":row["email"]}


# Both directions of a block apply to posts, originals, profile links, media,
# notifications and every ancestor of a reply.
POST_CTE = """
WITH RECURSIVE hidden(id) AS (
 SELECT target FROM blocks WHERE owner=:me UNION SELECT owner FROM blocks WHERE target=:me UNION SELECT user_id FROM suspensions
), readable_posts AS (
 SELECT p.* FROM posts p LEFT JOIN posts o ON o.id=p.original
 WHERE (p.author=:me OR (p.visibility='public' AND p.review_status='published')) AND p.author NOT IN hidden
 AND (p.original IS NULL OR ((o.author=:me OR (o.visibility='public' AND o.review_status='published')) AND o.author NOT IN hidden))
)
"""


def scoped_comments(root_filter):
    # Each caller supplies a fixed SQL predicate restricting the recursive traversal.
    return f""", readable_comments AS (
 SELECT c.* FROM comments c JOIN readable_posts p ON p.id=c.post
 WHERE {root_filter} AND c.parent IS NULL AND c.author NOT IN hidden AND (c.author=:me OR c.review_status='published')
 UNION ALL
 SELECT c.* FROM comments c JOIN readable_comments parent ON c.parent=parent.id
 WHERE c.author NOT IN hidden AND (c.author=:me OR c.review_status='published')
)
"""
POST_FIELDS = """
SELECT p.*, u.name, u.avatar, original_user.avatar AS original_avatar, COALESCE(o.body,p.body) AS displayed_body,
 o.author AS original_author, original_user.name AS original_name, o.created AS original_created,
 coalesce(o.article_title,p.article_title) source_title, coalesce(o.article_lead,p.article_lead) source_lead,
 coalesce(o.media_paragraphs,p.media_paragraphs) source_positions,
 coalesce(o.kind,p.kind) source_kind, coalesce(o.layout,p.layout) source_layout, coalesce(o.placement,p.placement) source_placement,
 (SELECT json_group_array(json_object('id',cast(a.id AS TEXT),'mime',a.mime,'duration',a.seconds,'label',a.label,'inspection',a.inspection,
     'hasPreview',a.has_preview,'width',a.width,'height',a.height))
    FROM (SELECT id,mime,seconds,label,inspection,preview IS NOT NULL AS has_preview,width,height,position
          FROM post_attachments WHERE post=coalesce(p.original,p.id) ORDER BY position) a) asset_json,
 (SELECT post FROM images WHERE post=COALESCE(p.original,p.id)) AS image_id,
 (SELECT seconds FROM video_posts WHERE post=COALESCE(p.original,p.id)) AS video_seconds,
 (SELECT label FROM media_labels WHERE post=COALESCE(p.original,p.id)) AS media_label,
 (SELECT inspection FROM media_labels WHERE post=COALESCE(p.original,p.id)) AS media_inspection,
 (SELECT post FROM thumbnails WHERE post=COALESCE(p.original,p.id) AND data IS NOT NULL) AS thumbnail_id,
 (SELECT count(*) FROM post_votes WHERE target=p.id AND value=1 AND user_id NOT IN hidden) AS likes,
 (SELECT count(*) FROM post_votes WHERE target=p.id AND value=-1 AND user_id NOT IN hidden) AS dislikes,
 coalesce((SELECT value FROM post_votes WHERE target=p.id AND user_id=:me),0) AS mine,
 (SELECT count(*) FROM readable_comments WHERE post=p.id) AS ncomments,
 CASE WHEN p.visibility='public' AND coalesce(o.visibility,'public')='public' THEN (
   SELECT count(*) FROM post_views v WHERE v.post=p.id AND v.day BETWEEN CAST(strftime('%s','now') AS INTEGER)/86400-29
     AND CAST(strftime('%s','now') AS INTEGER)/86400 AND v.viewer!=p.author AND (o.author IS NULL OR v.viewer!=o.author) AND v.viewer NOT IN hidden
     AND NOT EXISTS(SELECT 1 FROM blocks b WHERE (b.owner=v.viewer AND b.target IN (p.author,o.author))
                                             OR (b.target=v.viewer AND b.owner IN (p.author,o.author)))
 ) END AS views
FROM selected_posts p JOIN users u ON u.id=p.author LEFT JOIN posts o ON o.id=p.original
LEFT JOIN users original_user ON original_user.id=o.author
"""



def select_posts(selection):
    return (POST_CTE + ", selected_posts AS (SELECT p.* FROM readable_posts p " + selection + ")"
            + scoped_comments("c.post IN (SELECT id FROM selected_posts)") + POST_FIELDS)


COMMENT_QUERY = POST_CTE + scoped_comments("c.post=:post") + """
SELECT c.*, u.name, u.avatar, scope.visibility post_visibility, (SELECT seconds FROM voice_comments a WHERE a.comment=c.id) AS audio_seconds,
 (SELECT count(*) FROM comment_votes WHERE target=c.id AND value=1 AND user_id NOT IN hidden) AS likes,
 (SELECT count(*) FROM comment_votes WHERE target=c.id AND value=-1 AND user_id NOT IN hidden) AS dislikes,
 coalesce((SELECT value FROM comment_votes WHERE target=c.id AND user_id=:me),0) AS mine
FROM readable_comments c JOIN users u ON u.id=c.author JOIN readable_posts scope ON scope.id=c.post
"""


def post_json(r):
    import json
    from provenance import public_source
    base = f"/v1/media/{r['id']}"
    attachments = []
    for item in json.loads(r["asset_json"]):
        source = public_source(item["label"], item["inspection"])
        path = base+"/items/"+item["id"]
        attachments.append({"id":item["id"],"kind":"video" if item["mime"].startswith("video/") else "image",
                            "path":path,"thumbnailPath":path+"/thumbnail" if item["hasPreview"] else None,
                            "duration":item["duration"],"aiLabel":"ai_generated" if source else None,"aiSource":source,"width":item["width"],"height":item["height"]})
    if not attachments and (r["video_seconds"] is not None or r["image_id"] is not None):
        source = public_source(r["media_label"], r["media_inspection"])
        video = r["video_seconds"] is not None
        attachments.append({"id":"legacy","kind":"video" if video else "image","path":base+"/video" if video else base,
                            "thumbnailPath":base+"/thumbnail" if r["thumbnail_id"] is not None else None,
                            "duration":r["video_seconds"],"aiLabel":"ai_generated" if source else None,"aiSource":source,"width":None,"height":None})
    first = attachments[0] if attachments else {}
    source = next((item["aiSource"] for item in attachments if item["aiSource"]), None)
    return {"id":str(r["id"]), "authorId":str(r["author"]), "authorName":r["name"], "text":r["displayed_body"],
            **({"authorAvatar":r["avatar"]} if r["avatar"] else {}),
            **({"originalAuthorAvatar":r["original_avatar"]} if r["original_avatar"] else {}),
            **({"deviceModel": r["device_model"]} if r["device_model"] is not None else {}),
            **({"locationCity": r["location_city"]} if r["location_city"] is not None else {}),
            "moderationStatus":r["review_status"] if r["visibility"]=="public" else "published",
            "videoPath":first.get("path") if first.get("kind")=="video" else None,
            "aiLabel":"ai_generated" if source else None,"aiSource":source,
            "videoDuration":first.get("duration"),"imagePath":first.get("path") if first.get("kind")=="image" else None,
            "thumbnailPath":first.get("thumbnailPath"),"attachments":attachments,
            **({"articleTitle":r["source_title"], "articleLead":r["source_lead"],
                "mediaParagraphs":json.loads(r["source_positions"] or "[]")} if r["source_title"] is not None else {}),
            "kind":r["source_kind"],"version":r["version"],"layout":r["source_layout"],"placement":r["source_placement"],
            "commentary":r["body"] if r["original"] else None,
            **({"originalAuthorId":str(r["original_author"]), "originalAuthorName":r["original_name"],
                "originalCreatedAt":r["original_created"]} if r["original"] else {}),
            "visibility":r["visibility"], "createdAt":r["created"], "likes":r["likes"], "dislikes":r["dislikes"],
            "myReaction":r["mine"], "commentCount":r["ncomments"], "viewCount":r["views"], "originalId":str(r["original"]) if r["original"] else None}


def comment_json(r):
    return {"id":str(r["id"]), "postId":str(r["post"]), "authorId":str(r["author"]), "authorName":r["name"],
            **({"authorAvatar":r["avatar"]} if r["avatar"] else {}),
            "moderationStatus":r["review_status"] if r["post_visibility"]=="public" else "published", "audioPath":f"/v1/media/{r['post']}/audio/{r['id']}" if r["audio_seconds"] is not None else None,
            "audioDuration":r["audio_seconds"], "text":r["body"], "parentId":str(r["parent"]) if r["parent"] else None, "createdAt":r["created"],
            "likes":r["likes"], "dislikes":r["dislikes"], "myReaction":r["mine"]}


def fetch_post(db, me, post):
    result = db.execute(select_posts("WHERE p.id=:post"), {"me":me,"post":post}).fetchone()
    if result is None:
        missing()
    return result


def fetch_comment(db, me, post, comment):
    result = db.execute(COMMENT_QUERY+" WHERE c.post=:post AND c.id=:id", {"me":me,"post":post,"id":comment}).fetchone()
    if result is None:
        missing()
    return result


def notice(db, recipient, actor, kind, post=None, comment=None, message=None):
    if recipient != actor:
        db.execute("INSERT INTO notifications(recipient,actor,kind,post,comment,created,message) VALUES(?,?,?,?,?,?,?)",
                   (recipient,actor,kind,post,comment,now(),message))
