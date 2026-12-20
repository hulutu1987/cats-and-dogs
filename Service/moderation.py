"""Server-owned media gate and local operator decisions. Mutations require a write transaction."""
import pwd
import os
import unicodedata

from media_policy import marked_attachments
from storage import notice, now


def child_safety_signal(text):
    """Triage explicit concerns in existing forms. Never infer a violation or sanction a user."""
    compact = "".join(c for c in unicodedata.normalize("NFKC", text).casefold() if c.isalnum())
    return any(term in compact for term in (
        "儿童安全", "兒童安全", "儿童保护", "兒童保護", "未成年", "儿童性", "兒童性",
        "儿童色情", "兒童色情", "性侵儿童", "性侵兒童", "儿童受害", "兒童受害",
        "childsafety", "childabuse", "childsexual", "childexploitation", "csam", "csae",
    ))


def repeat_report(db, prior, reason):
    # A second submission may include a safety concern missing from the original.
    # Keep one open case and preserve both statements on its first escalation.
    if child_safety_signal(reason) and not child_safety_signal(prior["reason"]):
        db.execute("UPDATE reports SET reason=reason || char(10) || ? WHERE id=?", (reason, prior["id"]))
    return {"id":str(prior["id"])}


def upgrade(db):
    if not db.execute("SELECT 1 FROM migrations WHERE name='report_subjects_v1'").fetchone():
        db.execute("""CREATE TABLE report_subjects(report INTEGER PRIMARY KEY REFERENCES reports ON DELETE CASCADE,
                   subject INTEGER REFERENCES users ON DELETE SET NULL)""")
        db.execute("""INSERT INTO report_subjects SELECT r.id,CASE WHEN r.is_comment THEN c.author ELSE coalesce(o.author,p.author) END
                   FROM reports r LEFT JOIN posts p ON p.id=r.post LEFT JOIN posts o ON o.id=p.original
                   LEFT JOIN comments c ON c.id=r.comment""")
        db.execute("INSERT INTO migrations VALUES('report_subjects_v1')")
    if db.execute("SELECT 1 FROM migrations WHERE name='media_review_v1'").fetchone():
        return
    for table in ("posts", "comments"):
        db.execute(f"ALTER TABLE {table} ADD COLUMN review_status TEXT NOT NULL DEFAULT 'published' "
                   "CHECK(review_status IN ('pending','published'))")
        db.execute(f"CREATE INDEX {table}_pending ON {table}(created,id) WHERE review_status='pending'")
    for media, table, key in (("images","posts","post"), ("video_posts","posts","post"), ("voice_comments","comments","comment")):
        db.execute(f"UPDATE {table} SET review_status='pending' WHERE id IN (SELECT {key} FROM {media})")
        db.execute(f"""CREATE TRIGGER hold_{media} AFTER INSERT ON {media} BEGIN
                   UPDATE {table} SET review_status='pending' WHERE id=NEW.{key}; END""")
    db.execute("CREATE TABLE suspensions(user_id INTEGER PRIMARY KEY REFERENCES users ON DELETE CASCADE, created INTEGER NOT NULL)")
    db.execute("""CREATE TABLE moderation_actions(id INTEGER PRIMARY KEY, operator TEXT NOT NULL, kind TEXT NOT NULL,
                target INTEGER NOT NULL, action TEXT NOT NULL, reason TEXT NOT NULL, created INTEGER NOT NULL)""")
    db.execute("CREATE INDEX reports_open ON reports(created,id) WHERE status='open'")
    db.execute("CREATE INDEX support_open ON support(created,id) WHERE status='open'")
    db.execute("INSERT INTO migrations VALUES('media_review_v1')")


PENDING = """
  SELECT 'post' kind,p.id,p.author,p.id post,
       coalesce(p.article_title || char(10) || p.article_lead || char(10),'') || p.body AS body,p.created,
       CASE WHEN EXISTS(SELECT 1 FROM post_attachments a WHERE a.post=p.id) THEN 'attachments'
            WHEN EXISTS(SELECT 1 FROM video_posts v WHERE v.post=p.id) THEN 'video' ELSE 'image' END media
  FROM posts p WHERE p.review_status='pending' AND p.visibility='public'
       AND p.author NOT IN (SELECT user_id FROM suspensions)
  UNION ALL
  SELECT 'comment',c.id,c.author,c.post,c.body,c.created,'voice'
  FROM comments c JOIN posts p ON c.post=p.id LEFT JOIN posts o ON o.id=p.original
  WHERE c.review_status='pending' AND p.visibility='public' AND p.review_status='published'
    AND (p.original IS NULL OR (o.visibility='public' AND o.review_status='published'))
    AND c.author NOT IN (SELECT user_id FROM suspensions) AND p.author NOT IN (SELECT user_id FROM suspensions)
    AND (o.id IS NULL OR o.author NOT IN (SELECT user_id FROM suspensions))
"""


def record(db, kind, target, action, reason):
    if not isinstance(reason,str) or not 1 <= len(reason.strip()) <= 500:
        raise ValueError("请填写 1 至 500 字的处理依据，勿包含举报者身份或敏感信息。")
    db.execute("INSERT INTO moderation_actions(operator,kind,target,action,reason,created) VALUES(?,?,?,?,?,?)",
               (pwd.getpwuid(os.geteuid()).pw_name,kind,target,action,reason.strip(),now()))


def queue_item(db, kind, target):
    row = db.execute("SELECT * FROM ("+PENDING+") WHERE kind=? AND id=?", (kind,target)).fetchone()
    if row is None:
        raise ValueError("此项已处理、撤回或不再公开。")
    return row


def export_media(row, path):
    if row is None:
        raise ValueError("该项没有相应媒体。")
    try:
        with os.fdopen(os.open(path,os.O_EXCL|os.O_CREAT|os.O_WRONLY,0o600),"wb") as handle:
            handle.write(row["data"])
    except FileExistsError as exc:
        raise ValueError("请选择尚不存在的私有文件。") from exc


def review(db, kind, target, action, reason, version=None, reviewed_ids=None):
    row = queue_item(db,kind,target)
    if action not in ("approve","reject"):
        raise ValueError("请选择批准或拒绝。")
    if kind=="post":
        current = db.execute("SELECT version FROM posts WHERE id=?",(target,)).fetchone()[0]
        if (version is not None or current!=1) and version!=current:
            raise ValueError("请重新检查当前版本并传入 --version。")
        if action == "approve":
            source = db.execute("SELECT coalesce(original,id) FROM posts WHERE id=?", (target,)).fetchone()[0]
            if marked_attachments(db, source):
                raise ValueError("包含已识别的 AI 生成图片或视频，无法批准发布。请按社区规则处理。")
        ids = [r[0] for r in db.execute("SELECT id FROM post_attachments WHERE post=? ORDER BY position",(target,))]
        if action=="approve" and len(ids)>1 and sorted(reviewed_ids or [])!=sorted(ids):
            raise ValueError("请逐件检查全部附件，然后以 --reviewed-attachments 提交本版的全部附件编号。")
    record(db,kind,target,action,reason)
    table = "posts" if kind=="post" else "comments"
    if action=="reject":
        db.execute(f"DELETE FROM {table} WHERE id=?",(target,))
    else:
        db.execute(f"UPDATE {table} SET review_status='published' WHERE id=?",(target,))
        if kind=="comment":
            parent = db.execute("SELECT p.author host,c.parent,reply.author respondent FROM comments c "
                                "JOIN posts p ON c.post=p.id LEFT JOIN comments reply ON reply.id=c.parent WHERE c.id=?",(target,)).fetchone()
            event = "reply" if parent["parent"] else "comment"
            if not db.execute("SELECT 1 FROM notifications WHERE comment=? AND kind=?",(target,event)).fetchone():
                notice(db,parent["respondent"] if parent["parent"] else parent["host"],row["author"],event,row["post"],target)
    result = "已通过审核" if action=="approve" else "未通过审核，已移除"
    notice(db,row["author"],None,"report",message=f"你的{'帖子' if kind=='post' else '评论'} #{target} {result}。{reason}")


def suspend(db, user, reason, restore=False):
    if not db.execute("SELECT 1 FROM users WHERE id=?",(user,)).fetchone():
        raise ValueError("账号不存在。")
    if restore:
        changed = db.execute("DELETE FROM suspensions WHERE user_id=?",(user,)).rowcount
    else:
        changed = db.execute("INSERT OR IGNORE INTO suspensions VALUES(?,?)",(user,now())).rowcount
    if not changed:
        raise ValueError("账号已处于该状态。")
    record(db,"account",user,"restore" if restore else "suspend",reason)
    db.execute("DELETE FROM sessions WHERE user_id=?",(user,))
    db.execute("UPDATE state SET revision=revision+1 WHERE id=1")


def work_queue(db, hours):
    """An operator can prioritize explicit safety reports without logging user content."""
    cutoff = now()-hours*3600
    db.create_function("safety_signal", 1, child_safety_signal)
    rows = db.execute("""SELECT * FROM (
        SELECT 'report' kind,id,created,safety_signal(reason) urgent FROM reports WHERE status='open'
        UNION ALL SELECT 'support',id,created,safety_signal(body) FROM support WHERE status='open'
        UNION ALL SELECT kind,id,created,0 FROM ("""+PENDING+""")
        ) ORDER BY urgent DESC,created,id,kind""").fetchall()
    return [{"kind":r["kind"],"id":r["id"],"created":r["created"],"overdue":r["created"]<=cutoff,
             "urgent":bool(r["urgent"])} for r in rows]
