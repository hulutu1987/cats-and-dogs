"""Post editions, accountable publishing and ordered media for both mobile clients."""
from datetime import datetime, timezone, timedelta
import io
import json
import re
import unicodedata

from media import VIDEO_LIMIT, prepare_upload
from media_policy import check_edition
from storage import ApiError, bad, missing, now, oid, text_value
from trends import index_post

DAILY_LIMIT = 3
WEEKLY_LIMIT = 1
SHORT_LIMIT = 3000
LONG_LIMIT = 20000
MAX_ATTACHMENTS = 9
ARTICLE_KEYS = {"articleTitle", "articleLead", "mediaParagraphs"}
POST_KEYS = {"requestId","text","kind","visibility","attachments","imageBase64","videoBase64",
             "placement","layout"} | ARTICLE_KEYS
ORIGIN_KEYS = {"deviceModel", "locationCity"}
DIRECTIONS = ("before","after")
LAYOUTS = ("grid","stack","grid4","grid6","grid9","horizontal")


def migrate(db):
    if not db.execute("SELECT 1 FROM migrations WHERE name='post_origin_v1'").fetchone():
        db.execute("ALTER TABLE posts ADD COLUMN device_model TEXT")
        db.execute("ALTER TABLE posts ADD COLUMN location_city TEXT")
        db.execute("INSERT INTO migrations VALUES('post_origin_v1')")
    if not db.execute("SELECT 1 FROM migrations WHERE name='post_editions_v1'").fetchone():
        db.execute("ALTER TABLE posts ADD COLUMN kind TEXT NOT NULL DEFAULT 'standard'")
        db.execute("ALTER TABLE posts ADD COLUMN version INTEGER NOT NULL DEFAULT 1")
        db.execute("ALTER TABLE posts ADD COLUMN layout TEXT NOT NULL DEFAULT 'grid'")
        db.execute("ALTER TABLE posts ADD COLUMN placement TEXT NOT NULL DEFAULT 'after'")
        db.execute("""INSERT OR IGNORE INTO reported_editions
                   SELECT r.id,coalesce(p.original,p.id),1 FROM reports r JOIN posts p ON p.id=r.post
                   WHERE r.is_comment=0 AND r.status='open'""")
        db.execute("INSERT INTO migrations VALUES('post_editions_v1')")
    if not db.execute("SELECT 1 FROM migrations WHERE name='article_header_v1'").fetchone():
        # Nulls keep old long posts readable without promoting their first inline photo to a cover.
        for name in ("article_title", "article_lead", "media_paragraphs"):
            db.execute(f"ALTER TABLE posts ADD COLUMN {name} TEXT")
        db.execute("INSERT INTO migrations VALUES('article_header_v1')")
    if not db.execute("SELECT 1 FROM migrations WHERE name='publishing_limits_v2'").fetchone():
        if "counts_quota" in {r[1] for r in db.execute("PRAGMA table_info(post_publications)")}:
            # Keep the old journal intact, including any historical entitlements.
            # Deleted posts retain their original slot in the active journal too.
            db.execute("ALTER TABLE post_publications RENAME TO post_publications_legacy")
            db.execute("""CREATE TABLE post_publications (
                post_id INTEGER PRIMARY KEY, owner INTEGER NOT NULL REFERENCES users ON DELETE CASCADE,
                published_at INTEGER NOT NULL, kind TEXT NOT NULL CHECK(kind IN ('standard','long')))""")
            db.execute("""INSERT INTO post_publications
                SELECT j.post_id,j.owner,j.published_at,
                       coalesce(p.kind,CASE WHEN j.counts_quota=0 THEN 'long' ELSE 'standard' END)
                FROM post_publications_legacy j LEFT JOIN posts p ON p.id=j.post_id""")
        db.execute("""INSERT OR IGNORE INTO post_publications(post_id,owner,published_at,kind)
                      SELECT id,author,created,kind FROM posts""")
        db.execute("INSERT INTO migrations VALUES('publishing_limits_v2')")
    db.execute("CREATE INDEX IF NOT EXISTS publication_period ON post_publications(owner,kind,published_at)")


def validate_visibility(body):
    visibility = body.get("visibility")
    if visibility not in ("private","public"):
        bad("请选择公开或仅自己可见。")
    return visibility


def enum_value(value, choices):
    if value not in choices:
        bad("贴文类型或排版设置无效。")
    return value


def owned_post(db, owner, post):
    row = db.execute("SELECT * FROM posts WHERE id=? AND author=?",(post,owner)).fetchone()
    if row is None: missing()
    return row


def require_version(row, version):
    if type(version) != int or version < 1:
        bad("编辑时需要原帖的版本号。")
    if row["version"] != version:
        raise ApiError(409,"post_conflict","这篇帖子已在另一台设备更新，请重新载入后编辑。")


def quote(db, owner, kind, row=None, *, at=None):
    enum_value(kind,("standard","long"))
    if row is not None and kind != row["kind"]:
        bad("已发布的内容不能更改篇幅类型。")
    start = datetime.fromtimestamp(now() if at is None else at, timezone.utc).replace(
        hour=0,minute=0,second=0,microsecond=0)
    if kind == "long":
        start -= timedelta(days=start.weekday())
        period,limit,end = "week",WEEKLY_LIMIT,start+timedelta(days=7)
    else:
        period,limit,end = "day",DAILY_LIMIT,start+timedelta(days=1)
    expires = int(end.timestamp())
    used = db.execute("SELECT count(*) FROM post_publications WHERE owner=? AND kind=? "
                      "AND published_at>=? AND published_at<?",(owner,kind,int(start.timestamp()),expires)).fetchone()[0]
    remaining = max(0,limit-used)
    return {"kind":kind,"period":period,"limit":limit,"remaining":remaining,"resetAt":expires,
            "allowed":row is not None or remaining>0}


def check_limit(db, owner, body, row=None, *, at=None):
    kind = body.get("kind",row["kind"] if row else "standard")
    if not quote(db,owner,kind,row,at=at)["allowed"]:
        message = "本周已发布 1 篇长篇，请下周再发布。" if kind=="long" else "今天已发布 3 条短动态，请明天再发布。"
        raise ApiError(429,"quota_exhausted",message)
    return kind


def record_publication(db, owner, post, kind, created):
    db.execute("INSERT INTO post_publications(post_id,owner,published_at,kind) VALUES(?,?,?,?)",
               (post,owner,created,kind))


def validate_origin(body):
    for key in ORIGIN_KEYS.intersection(body):
        value = body[key]
        if (not isinstance(value, str) or not 1 <= len(value) <= 80 or not value.strip()
                or any(unicodedata.category(c) in {"Cc", "Cf", "Cs", "Zl", "Zp"} for c in value)):
            bad("手机型号和发布城市须为 1 至 80 个单行字符。")


def validate_input(body, editing=False):
    if set(body) - (POST_KEYS | ({"version"} if editing else ORIGIN_KEYS)):
        bad("贴文请求包含不支持的字段。")
    validate_origin(body)
    if "kind" in body: enum_value(body["kind"],("standard","long"))
    if "visibility" in body: validate_visibility(body)
    if "placement" in body: enum_value(body["placement"],DIRECTIONS)
    if "layout" in body: enum_value(body["layout"],LAYOUTS)
    raw = body.get("attachments",[])
    if not isinstance(raw,list) or len(raw)>MAX_ATTACHMENTS:
        bad("每篇最多放置 9 个附件，含长文封面。")
    if "attachments" in body and ("imageBase64" in body or "videoBase64" in body):
        bad("请选择一种媒体提交方式。")
    if editing and ("imageBase64" in body or "videoBase64" in body):
        bad("编辑媒体时请提交完整的有序附件列表。")
    seen = set()
    total = 0
    for asset in raw:
        if not isinstance(asset,dict): bad("媒体格式无效。")
        if set(asset)=={"id"}:
            identifier = asset["id"]
            if not editing or not isinstance(identifier,str) or not (identifier=="legacy" or re.fullmatch("[1-9][0-9]{0,17}",identifier)):
                bad("请使用原帖已有的附件编号。")
            if identifier in seen: bad("附件不能重复。")
            seen.add(identifier)
        elif set(asset)=={"kind","dataBase64"}:
            enum_value(asset["kind"],("image","video"))
            data = asset["dataBase64"]
            if not isinstance(data,str) or not data: bad("附件没有数据。")
            total += len(data)//4*3 - (len(data)-len(data.rstrip("=")))
        else:
            bad("附件字段无效。")
    if total>VIDEO_LIMIT: bad("整篇贴文的附件合计最多 24 MiB。")


def prepare_attachments(body):
    return [None if "id" in item else prepare_upload({item["kind"]+"Base64":item["dataBase64"]},"post")
            for item in body["attachments"]]


def image_dimensions(data):
    if not data: return None,None
    try:
        from PIL import Image
        with Image.open(io.BytesIO(data)) as picture: return picture.size
    except (ImportError,OSError,ValueError): return None,None


def legacy_row(db, post):
    return db.execute("""SELECT i.mime,i.data,t.data preview,NULL seconds,m.label,coalesce(m.inspection,'untested') inspection
        FROM images i LEFT JOIN thumbnails t ON t.post=i.post LEFT JOIN media_labels m ON m.post=i.post WHERE i.post=?
        UNION ALL SELECT v.mime,v.data,t.data,v.seconds,m.label,coalesce(m.inspection,'untested')
        FROM video_posts v LEFT JOIN thumbnails t ON t.post=v.post LEFT JOIN media_labels m ON m.post=v.post WHERE v.post=?""",
                      (post,post)).fetchone()


def insert_asset(db, post, position, mime, data, preview, seconds, label, inspection):
    width,height = image_dimensions(preview if mime.startswith("video/") else data)
    db.execute("INSERT INTO post_attachments(post,position,mime,data,preview,seconds,label,inspection,width,height) "
               "VALUES(?,?,?,?,?,?,?,?,?,?)",(post,position,mime,data,preview,seconds,label,inspection,width,height))


def replace_attachments(db, post, specs, prepared):
    # Move existing rows aside so reordering cannot conflict with UNIQUE(post,position).
    db.execute("UPDATE post_attachments SET position=-position-1 WHERE post=?",(post,))
    for index,(item,upload) in enumerate(zip(specs,prepared or [])):
        if "id" not in item:
            insert_asset(db,post,index,upload.mime,upload.data,upload.preview,upload.duration or None,upload.ai_label,upload.inspection)
        elif item["id"]=="legacy":
            old = legacy_row(db,post)
            if old is None: bad("原帖中找不到这个附件。")
            insert_asset(db,post,index,*old)
        elif db.execute("UPDATE post_attachments SET position=? WHERE post=? AND id=? AND position<0",
                        (index,post,oid(item["id"]))).rowcount!=1:
            bad("原帖中找不到这个附件。")
    db.execute("DELETE FROM post_attachments WHERE post=? AND position<0",(post,))
    for table in ("images","video_posts","thumbnails","media_labels"):
        db.execute(f"DELETE FROM {table} WHERE post=?",(post,))
    size = db.execute("SELECT coalesce(sum(length(data)),0) FROM post_attachments WHERE post=?",(post,)).fetchone()[0]
    if size>VIDEO_LIMIT: bad("整篇贴文的附件合计最多 24 MiB。")


def article_header(db, row, body, text, prepared):
    """Validate the publishable article without mutating rows or consuming a slot."""
    if not text:
        bad("请填写长文正文。")
    title = body.get("articleTitle", row["article_title"] if row else None)
    lead = body.get("articleLead", row["article_lead"] if row else None)
    if not isinstance(title, str) or not title.strip() or len(title.strip()) > 80 or len(title.strip().splitlines()) != 1:
        bad("请填写 1 至 80 个字符的单行长文标题。")
    if not isinstance(lead, str) or not lead.strip() or len(lead.strip()) > 240:
        bad("请填写 1 至 240 个字符的长文前文。")
    title = text_value({"title":title}, "title", 80, check_content=True)
    lead = text_value({"lead":lead}, "lead", 240, check_content=True)
    existing = {}
    if row:
        existing = {str(item[0]): item[1] for item in db.execute(
            "SELECT id,mime FROM post_attachments WHERE post=? ORDER BY position", (row["id"],))}
        if not existing:
            mime = db.execute("SELECT mime FROM images WHERE post=? UNION ALL SELECT mime FROM video_posts WHERE post=?",
                              (row["id"], row["id"])).fetchone()
            if mime:
                existing["legacy"] = mime[0]
    if "attachments" in body:
        types = [existing.get(item["id"], "") if "id" in item else upload.mime
                 for item, upload in zip(body["attachments"], prepared or ())]
    elif row:
        types = list(existing.values())
    else:
        types = [prepared.mime] if prepared is not None else []
    if not types or not types[0].startswith("image/"):
        bad("请先添加一张图片作为长文封面。")
    end = text.count("\n") + 1
    positions = body.get("mediaParagraphs", [end] * (len(types)-1))
    if "mediaParagraphs" not in body and row and row["media_paragraphs"] and "attachments" not in body:
        positions = [min(end,n) for n in json.loads(row["media_paragraphs"])]
    if (not isinstance(positions, list) or len(positions) != len(types)-1
            or any(type(n) != int or n < 0 or n > end for n in positions)):
        bad("长文中的图片或视频位置无效，请重新选择插入段落。")
    return title, lead, json.dumps(positions)


def write_post(db, owner, body, prepared, row=None):
    editing = row is not None
    validate_input(body,editing)
    if editing: require_version(row,body.get("version"))
    if "attachments" in body and len(body["attachments"]) != len(prepared or ()):
        bad("附件处理未完成，请重试。")
    check_edition(db, body, prepared, row)
    created = now()
    kind = check_limit(db,owner,body,row,at=created)
    visibility = validate_visibility(body) if "visibility" in body or not editing else row["visibility"]
    layout = body.get("layout",row["layout"] if editing else "grid")
    placement = body.get("placement",row["placement"] if editing else "after")
    repost = bool(editing and row["original"])
    if repost and (body.get("attachments") or "layout" in body and layout!=row["layout"] or "placement" in body and placement!=row["placement"]):
        bad("转发只能修改自己的附言与可见范围。")
    if editing:
        has_media = has_attachments(db,row["id"]) if "attachments" not in body else bool(body["attachments"])
    else:
        has_media = bool(body.get("attachments")) or prepared is not None and "attachments" not in body
    text = text_value({"text":body.get("text",row["body"] if editing else "")},"text",
                      LONG_LIMIT if kind=="long" else SHORT_LIMIT,0 if has_media or repost else 1,True)
    header = None
    if kind == "long" and not repost:
        layout, placement = "stack", "after"
        header = article_header(db, row, body, text, prepared)
    elif any(key in body and body[key] not in (None, "", []) for key in ARTICLE_KEYS):
        bad("只有长文可以设置封面、标题、前文和段落位置。")
    if editing:
        post = row["id"]
        db.execute("UPDATE posts SET body=?,kind=?,visibility=?,layout=?,placement=?,version=version+1 WHERE id=?",
                   (text,kind,visibility,layout,placement,post))
    else:
        post = db.execute("""INSERT INTO posts(author,body,visibility,kind,layout,placement,created,device_model,location_city)
                             VALUES(?,?,?,?,?,?,?,?,?)""",
                          (owner,text,visibility,kind,layout,placement,created,
                           body.get("deviceModel"),body.get("locationCity"))).lastrowid
    if "attachments" in body and not repost:
        replace_attachments(db,post,body["attachments"],prepared)
    elif not editing and prepared is not None:
        # The existing media paths remain readable for clients which upload a single legacy file.
        if prepared.mime.startswith("video/"):
            db.execute("INSERT INTO video_posts VALUES(?,?,?,?)",(post,prepared.mime,prepared.duration,prepared.data))
        else:
            db.execute("INSERT INTO images VALUES(?,?,?)",(post,prepared.mime,prepared.data))
        db.execute("INSERT INTO thumbnails VALUES(?,?)",(post,prepared.preview))
        db.execute("INSERT INTO media_labels VALUES(?,?,?)",(post,prepared.ai_label,prepared.inspection))
    db.execute("DELETE FROM post_topics WHERE post=?",(post,))
    if header:
        db.execute("UPDATE posts SET article_title=?,article_lead=?,media_paragraphs=? WHERE id=?", (*header,post))
    index_post(db,post,"\n".join([header[0],header[1],text]) if header else text)
    if not repost:
        db.execute("UPDATE posts SET review_status=? WHERE id=?",("pending" if has_media else "published",post))
    if not editing: record_publication(db,owner,post,kind,created)
    return post


def has_attachments(db,post):
    return db.execute("SELECT EXISTS(SELECT 1 FROM post_attachments WHERE post=? UNION ALL SELECT 1 FROM images WHERE post=? "
                      "UNION ALL SELECT 1 FROM video_posts WHERE post=?)",(post,post,post)).fetchone()[0]
