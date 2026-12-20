"""Unlisted, revocable public readers for explicitly shared post editions."""
import base64
from contextlib import closing
from datetime import datetime, timezone
from html import escape
from io import BytesIO
import os
from pathlib import Path
import re
import secrets

from media_policy import require_clean_post
from previews import Image
from storage import ApiError, POST_CTE, bad, connect, missing

READER = Path(__file__).resolve().parent / "deploy" / "full" / "reader"
ASSETS = {"/mark.png":"image/png", "/share-preview.png":"image/png",
          "/reader.js":"text/javascript; charset=utf-8", "/reader.css":"text/css; charset=utf-8"}
ROUTE = re.compile(r"/p/([a-f0-9]{32})(\.json|/card\.jpg|/)?")
HEADERS = {
    "Content-Security-Policy": "default-src 'none'; script-src 'self'; style-src 'self'; "
                               "connect-src 'self'; img-src 'self' data:; base-uri 'none'; "
                               "frame-ancestors 'none'; form-action 'none'",
    "Referrer-Policy": "no-referrer",
    "X-Robots-Tag": "noindex, nofollow, noarchive",
}
MAX_COVER = 128 * 1024


def _published(db, me, post):
    # Use the feed's visibility, suspension and block checks without reading
    # comments, locations or engagement data. Anonymous users have no owner view.
    row = db.execute(POST_CTE + """
        SELECT p.id,p.version,p.original,p.body AS note,p.visibility,p.review_status,
               r.id AS source,r.body,r.article_title,r.article_lead,r.created,
               r.visibility AS root_visibility,r.review_status AS root_status,
               u.name,writer.name AS writer
        FROM readable_posts p JOIN posts r ON r.id=coalesce(p.original,p.id)
        JOIN users u ON u.id=r.author JOIN users writer ON writer.id=p.author
        WHERE p.id=:post
    """, {"me":me, "post":post}).fetchone()
    if not row:
        missing()
    if row["visibility"] != "public" or row["root_visibility"] != "public":
        raise ApiError(403, "restricted_post", "仅可分享公开帖子。")
    if row["review_status"] != "published" or row["root_status"] != "published":
        raise ApiError(409, "moderation_pending", "审核通过后可分享。")
    require_clean_post(db, row["source"], repost=True)
    return row


def _cover(db, row):
    # Never serve arbitrary bytes supplied by the sharer. Use the first
    # approved photograph, never a video frame or an unreviewed replacement.
    source = row["source"]
    item = db.execute("""SELECT coalesce(preview,data) FROM post_attachments
                      WHERE post=? AND mime LIKE 'image/%' ORDER BY position LIMIT 1""", (source,)).fetchone()
    if not item:
        item = db.execute("""SELECT coalesce(t.data,i.data) FROM images i
                          LEFT JOIN thumbnails t ON t.post=i.post WHERE i.post=?""", (source,)).fetchone()
    if not item:
        bad("这篇帖子没有可用的图片封面。")
    if Image is None:
        return None
    from PIL import ImageDraw, ImageFont, ImageOps
    try:
        with Image.open(BytesIO(item[0])) as original:
            if original.width * original.height > 24_000_000:
                return None
            original.thumbnail((900, 720))
            photo = ImageOps.exif_transpose(original).convert("RGBA")
        size = max(640,photo.width), max(320,photo.height)
        canvas = Image.new("RGB", size, "#f5effc")
        canvas.paste(photo, ((size[0]-photo.width)//2, (size[1]-photo.height)//2), photo)
        # Fail closed to a text-only reader if this host cannot render the credit.
        candidates = [os.getenv("CATS_DOGS_WATERMARK_FONT"), "/System/Library/Fonts/Hiragino Sans GB.ttc",
                      "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc"]
        if row["name"].isascii():
            candidates.append("/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf")
        face = next((p for p in candidates if p and Path(p).is_file()), None)
        if not face:
            return None
        stamp = datetime.fromtimestamp(row["created"], timezone.utc).strftime("%Y-%m-%d %H:%M UTC")
        credit = "@" + row["name"] + "\n" + stamp
        draw = ImageDraw.Draw(canvas, "RGBA")
        font = ImageFont.truetype(face, 19)
        while font.size > 12 and font.getlength("@"+row["name"]) > size[0]-54:
            font = font.font_variant(size=font.size-1)
        at = (size[0]-24, 17)
        box = draw.multiline_textbbox(at, credit, font, anchor="ra", align="right", spacing=5)
        draw.rounded_rectangle((box[0]-11,box[1]-8,box[2]+11,box[3]+8), 10, fill=(23,18,35,200))
        draw.multiline_text(at, credit, "white", font, anchor="ra", align="right", spacing=5)
        for quality in (85, 70, 54, 38):
            output = BytesIO()
            canvas.save(output, "JPEG", quality=quality)
            if output.tell() <= MAX_COVER:
                return output.getvalue()
    except (OSError, ValueError, Image.DecompressionBombError):
        return None


def create_link(db, me, post, body):
    row = _published(db, me, post)
    if set(body) - {"version","cover"} or type(body.get("version")) is not int:
        bad("请提交当前帖子的版本号。")
    if body["version"] != row["version"]:
        raise ApiError(409, "post_conflict", "帖子已更新，请重新载入后分享。")
    saved = db.execute("SELECT token,cover IS NOT NULL FROM post_shares WHERE post=?", (post,)).fetchone()
    token = saved[0] if saved else secrets.token_hex(16)
    cover = None
    if "cover" in body:
        value = body["cover"]
        if not isinstance(value, str) or len(value) > 4*((MAX_COVER+2)//3):
            bad("分享卡片过大或格式无效。")
        try:
            raw = base64.b64decode(value, validate=True)
        except ValueError:
            bad("分享卡片格式无效。")
        if len(raw) > MAX_COVER or not raw.startswith(b"\xff\xd8\xff") or not raw.endswith(b"\xff\xd9"):
            bad("分享卡片格式无效。")
        if not saved or not saved[1]:
            cover = _cover(db, row)
    if not saved:
        db.execute("INSERT INTO post_shares(post,token,cover) VALUES(?,?,?)", (post,token,cover))
    elif cover:
        db.execute("UPDATE post_shares SET cover=? WHERE post=?", (cover,post))
    return {"url":"/p/"+token}


def _page(db, token):
    link = db.execute("SELECT post,cover FROM post_shares WHERE token=?", (token,)).fetchone()
    if not link:
        missing()
    try:
        row = _published(db, None, link["post"])
    except ApiError:
        missing()
    page = {"post":row["id"], "name":row["name"], "created":row["created"]*1000, "text":row["body"]}
    if row["original"]:
        page.update(by=row["writer"], note=row["note"])
    if row["article_title"]:
        page.update(title=row["article_title"], lead=row["article_lead"])
    return page, link["cover"]


def _preview(page, path, cover):
    origin = os.environ.get("CATS_DOGS_PUBLIC_ORIGIN", "").rstrip("/")
    if not re.fullmatch(r"https://[a-zA-Z0-9.-]+(?::[0-9]{1,5})?", origin):
        origin = ""
    title = page.get("title") or ("@" + page["name"] + " · cats&dogs")
    description = (page.get("lead") or page["text"] or title)[:200]
    tags = {"og:title":title, "og:description":description, "og:url":origin+path}
    if cover:
        tags.update({"og:image":origin+path+"/card.jpg", "og:image:type":"image/jpeg"})
    return "\n".join(f'<meta property="{key}" content="{escape(val, quote=True)}">' for key,val in tags.items())


def _reader_html(preview=""):
    # Only static Hosting uses the generic preview. The API can render the
    # approved edition directly, or omit the preview for a withdrawn link.
    html = (READER/"index.html").read_text(encoding="utf-8")
    before, _, tail = html.partition("<!--preview-->")
    _, _, after = tail.partition("<!--/preview-->")
    return ("text/html; charset=utf-8", (before + preview + after).encode("utf-8"))


def serve(handler, path):
    if path in ASSETS:
        handler.send_result(200, (ASSETS[path], (READER/path[1:]).read_bytes()), HEADERS)
        return True
    match = ROUTE.fullmatch(path)
    if not match:
        return False
    try:
        with closing(connect(handler.server.db_path)) as db, db:
            db.execute("BEGIN")
            page, cover = _page(db, match[1])
    except ApiError as exc:
        if exc.status != 404 or match[2] not in (None, "/"):
            raise
        # Return the same reader shell so a withdrawn link has a clear,
        # localized unavailable state, with no old text in its metadata.
        handler.send_result(404, _reader_html(), HEADERS)
        return True
    if match[2] == "/card.jpg":
        if not cover:
            missing()
        result = "image/jpeg", cover
    elif match[2] == ".json":
        if cover:
            page["cover"] = base64.b64encode(cover).decode("ascii")
        result = page
    else:
        result = _reader_html(_preview(page, path.rstrip("/"), cover))
    handler.send_result(200, result, HEADERS)
    return True
