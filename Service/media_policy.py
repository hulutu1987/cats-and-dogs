"""Publishing rules for photo and video posts. Never applied to text or audio."""
import hashlib

from provenance import public_source
from storage import ApiError


def _reject(index=None, *, repost=False):
    if repost:
        message = "原帖含 AI 生成的图片或视频，无法转发或重新发布。"
    else:
        prefix = f"第 {index + 1} 个附件" if index is not None else "作品"
        message = f"{prefix}含 AI 生成内容。请移除或替换相关图片或视频后再发布。"
    raise ApiError(422, "ai_media_prohibited", message, attachment_index=index)


def marked_attachments(db, post):
    """Map the old attachment IDs to their positions. A legacy prediction is not a declaration."""
    rows = db.execute("""
        SELECT CAST(id AS TEXT),position,label,inspection FROM post_attachments
        WHERE post=? AND label='ai_generated'
        UNION ALL
        SELECT 'legacy',0,label,inspection FROM media_labels
        WHERE post=? AND label='ai_generated'
    """, (post, post))
    return {key: position for key, position, label, status in rows if public_source(label, status)}


def require_clean_post(db, post, *, repost=False):
    marked = marked_attachments(db, post)
    if marked:
        _reject(None if repost else min(marked.values()), repost=repost)


def _is_known_copy(db, upload):
    # A downloaded legacy file no longer contains its original metadata. Compare
    # exact bytes only, using the partial indexes on the remaining flagged rows.
    # No original, digest or identifier of a rejected upload is kept in the DB.
    if not upload.original_digest:
        return False
    table = "video_posts" if upload.mime.startswith("video/") else "images"
    candidates = db.execute(f"""
        SELECT inspection,data FROM post_attachments
        WHERE label='ai_generated' AND length(data)=?
        UNION ALL
        SELECT m.inspection,f.data FROM media_labels m JOIN {table} f ON f.post=m.post
        WHERE m.label='ai_generated' AND length(f.data)=?
    """, (upload.original_size, upload.original_size))
    return any(public_source("ai_generated", status) and hashlib.sha256(data).digest() == upload.original_digest
               for status, data in candidates)


def check_edition(db, body, prepared, row):
    """Validate the proposed edition before updating content, or quotas."""
    if row is not None and row["original"]:
        require_clean_post(db, row["original"], repost=True)
        return
    if "attachments" not in body:
        if row is not None:
            require_clean_post(db, row["id"])
        elif prepared is not None:
            check_uploaded_file(db, prepared, 0)
        return
    retained = marked_attachments(db, row["id"]) if row is not None else {}
    for index, (spec, upload) in enumerate(zip(body["attachments"], prepared or ())):
        if "id" in spec:
            if spec["id"] in retained:
                _reject(index)
        else:
            check_uploaded_file(db, upload, index)


def check_uploaded_file(db, upload, index):
    if public_source(upload.ai_label, upload.inspection) or _is_known_copy(db, upload):
        _reject(index)
