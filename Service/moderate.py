#!/usr/bin/env python3
"""Review community media, reports, abuse and support as the service database owner."""
import argparse
import json
import os
from pathlib import Path
from moderation import export_media, queue_item, record, review, suspend, work_queue
from profiles import available_name
from server import DEFAULT_DB
from storage import connect, digest, notice, now


def resolve_report(db, report_id, action, reason):
    row = db.execute("SELECT * FROM reports WHERE id=? AND status='open'",(report_id,)).fetchone()
    if not row:
        raise ValueError("该举报不存在或已处理。")
    if not reason.strip():
        raise ValueError("请填写处理理由。")
    if action not in ("remove","dismiss"):
        raise ValueError("处理方式无效。")
    record(db,"report",report_id,action,reason)
    profile = db.execute("SELECT * FROM profile_reports WHERE report=?",(report_id,)).fetchone()
    if action=="remove" and profile:
        # Only remove the version seen by the reporter. Later profile edits require their own review.
        substitute = "社区用户"
        counter = 1
        while not available_name(db,substitute,profile["subject"]):
            substitute = f"社区用户{profile['subject']}-{counter}"
            counter += 1
        avatar = db.execute("SELECT avatar FROM users WHERE id=?", (profile["subject"],)).fetchone()[0]
        remove_avatar = profile["reported_avatar_digest"] == digest(avatar)
        db.execute("""UPDATE users SET
            name_key=CASE WHEN name=? THEN ? ELSE name_key END,
            name=CASE WHEN name=? THEN ? ELSE name END,
            bio=CASE WHEN bio=? THEN '' ELSE bio END,
            city=CASE WHEN city=? THEN '' ELSE city END,
            avatar=CASE WHEN ? THEN '' ELSE avatar END,
            website=CASE WHEN website=? THEN '' ELSE website END WHERE id=?""",
            (profile["reported_name"],substitute.lower(),profile["reported_name"],substitute,
             profile["reported_bio"],profile["reported_city"],remove_avatar,profile["reported_website"],profile["subject"]))
        notice(db,profile["subject"],None,"report",message=f"你的主页资料已由社区复核。{reason}")
    elif action == "remove":
        table, target = ("comments",row["comment"]) if row["is_comment"] else ("posts",row["post"])
        if target is not None:
            if table=="posts":
                # A repost carries the canonical original in every client, including all media.
                edition = db.execute("SELECT post,version FROM reported_editions WHERE report=?",(report_id,)).fetchone()
                if edition:
                    target = edition["post"]
                    version = db.execute("SELECT version FROM posts WHERE id=?",(target,)).fetchone()
                    if version is None or version[0]!=edition["version"]:
                        raise ValueError("举报时的贴文版本已失效，请复核现有内容后结案。")
                else:
                    target = db.execute("SELECT coalesce(original,id) FROM posts WHERE id=?",(target,)).fetchone()[0]
            author = db.execute(f"SELECT author FROM {table} WHERE id=?",(target,)).fetchone()[0]
            notice(db,author,None,"report",message=f"你发布的{'评论' if table=='comments' else '帖子'} #{target} 已由社区移除。{reason}")
            db.execute(f"DELETE FROM {table} WHERE id=?",(target,))
    db.execute("UPDATE reports SET status=?,decided=?,decision=? WHERE id=?",(action,now(),reason,report_id))
    wording = "已处理违规内容" if action=="remove" else "经复核已结案"
    notice(db,row["reporter"],None,"report",message=f"举报 #{report_id} {wording}。{reason}")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--db",type=Path,default=DEFAULT_DB)
    commands = p.add_subparsers(dest="command",required=True)
    commands.add_parser("reports")
    queue = commands.add_parser("queue",help="Urgent safety signals first, then oldest open work")
    queue.add_argument("--check-urgent",action="store_true",help="Exit 2 when any open item is marked urgent")
    queue.add_argument("--hours",type=int,default=24,help="Operator escalation threshold (hours)")
    queue.add_argument("--check-overdue",action="store_true",help="Exit 2 if the queue has overdue work")
    inspect = commands.add_parser("inspect",help="Read one pending submission; optionally export its actual media")
    inspect.add_argument("kind",choices=["post","comment"])
    inspect.add_argument("id",type=int)
    inspect.add_argument("--media",type=Path)
    inspect.add_argument("--attachment",type=int,help="ID from the listed post attachments")
    decision = commands.add_parser("review",help="Decide one currently public pending submission")
    decision.add_argument("kind",choices=["post","comment"])
    decision.add_argument("id",type=int)
    decision.add_argument("action",choices=["approve","reject"])
    decision.add_argument("reason")
    decision.add_argument("--version", type=int)
    decision.add_argument("--reviewed-attachments", nargs="+", type=int, metavar="ID")
    for operation in ("suspend","restore"):
        account = commands.add_parser(operation)
        account.add_argument("user_id",type=int)
        account.add_argument("reason")
    commands.add_parser("audit",help="Read the last 100 operator decisions")
    detail = commands.add_parser("report")
    detail.add_argument("id",type=int)
    detail.add_argument("--attachment",type=int)
    export = detail.add_mutually_exclusive_group()
    export.add_argument("--media",type=Path,help="Write this report's own image, video or voice attachment to a new private file")
    export.add_argument("--image",type=Path,help="Write the reported post image to a new private file for review")
    decision = commands.add_parser("resolve")
    decision.add_argument("id",type=int)
    decision.add_argument("action",choices=["remove","dismiss"])
    decision.add_argument("reason")
    commands.add_parser("tickets")
    reply = commands.add_parser("reply")
    reply.add_argument("id",type=int)
    reply.add_argument("text")
    args = p.parse_args()
    if not args.db.is_file():
        p.error("数据库尚未创建。")
    if args.db.stat().st_uid != os.geteuid():
        p.error("请使用拥有此数据库的专用操作系统账号。")
    db = connect(args.db)
    try:
        writes = args.command in ("review","resolve","reply","suspend","restore")
        db.execute("BEGIN IMMEDIATE" if writes else "BEGIN")
        if args.command == "queue":
            if not 1 <= args.hours <= 720:
                p.error("警戒阈值应为 1 至 720 小时。")
            rows = work_queue(db,args.hours)
            print(json.dumps(rows,ensure_ascii=False,indent=2))
            if (args.check_urgent and any(r["urgent"] for r in rows)
                    or args.check_overdue and any(r["overdue"] for r in rows)):
                p.exit(2)
        elif args.command == "inspect":
            row = queue_item(db,args.kind,args.id)
            item = dict(row)
            if args.kind=="post":
                item["version"] = db.execute("SELECT version FROM posts WHERE id=?",(args.id,)).fetchone()[0]
                item["attachments"] = [dict(n) for n in db.execute("SELECT id,position,mime FROM post_attachments WHERE post=? ORDER BY position",(args.id,))]
            print(json.dumps(item,ensure_ascii=False,indent=2))
            if args.media:
                if row["media"]=="attachments":
                    ids = item["attachments"]
                    asset = args.attachment if args.attachment is not None else ids[0]["id"] if len(ids)==1 else None
                    if asset is None: p.error("请用 --attachment 选择待导出的附件编号。")
                    attachment = db.execute("SELECT data FROM post_attachments WHERE post=? AND id=?",(args.id,asset)).fetchone()
                else:
                    media_table, key = {"image":("images","post"),"video":("video_posts","post"),
                                        "voice":("voice_comments","comment")}[row["media"]]
                    attachment = db.execute(f"SELECT data FROM {media_table} WHERE {key}=?",(args.id,)).fetchone()
                export_media(attachment,args.media)
        elif args.command == "review":
            review(db,args.kind,args.id,args.action,args.reason,args.version,args.reviewed_attachments)
        elif args.command in ("suspend","restore"):
            suspend(db,args.user_id,args.reason,restore=args.command=="restore")
        elif args.command == "audit":
            rows = db.execute("SELECT * FROM moderation_actions ORDER BY id DESC LIMIT 100")
            print(json.dumps([dict(r) for r in rows],ensure_ascii=False,indent=2))
        elif args.command == "reports":
            rows = db.execute("SELECT id,post,comment,reason,status,created,decided,decision FROM reports ORDER BY (status='open') DESC,created,id")
            print(json.dumps([dict(r) for r in rows],ensure_ascii=False,indent=2))
        elif args.command == "report":
            data = db.execute("SELECT r.*,subject.subject AS reportedAuthorId,pr.reported_name,pr.reported_bio,pr.reported_city,pr.reported_website,CASE WHEN r.is_comment THEN c.body ELSE coalesce(o.body,p.body) END AS content,p.body AS ownText,p.original AS originalId,"
                              "CASE WHEN NOT r.is_comment THEN coalesce(o.article_title,p.article_title) END AS articleTitle,"
                              "CASE WHEN NOT r.is_comment THEN coalesce(o.article_lead,p.article_lead) END AS articleLead,"
                              "(NOT r.is_comment AND i.post IS NOT NULL) AS has_image,(NOT r.is_comment AND v.post IS NOT NULL) AS has_video,a.comment IS NOT NULL AS has_audio "
                              "FROM reports r LEFT JOIN report_subjects subject ON subject.report=r.id LEFT JOIN profile_reports pr ON pr.report=r.id LEFT JOIN comments c ON c.id=r.comment "
                              "LEFT JOIN posts p ON p.id=r.post LEFT JOIN posts o ON o.id=p.original "
                              "LEFT JOIN images i ON i.post=coalesce(o.id,p.id) LEFT JOIN video_posts v ON v.post=coalesce(o.id,p.id) "
                              "LEFT JOIN voice_comments a ON a.comment=r.comment WHERE r.id=?",(args.id,)).fetchone()
            if data is None:
                p.error("举报不存在。")
            item = dict(data)
            source = data["originalId"] or data["post"]
            assets = [] if data["is_comment"] else [dict(n) for n in db.execute(
                "SELECT id,position,mime FROM post_attachments WHERE post=? ORDER BY position",(source,))]
            item["attachments"] = assets
            print(json.dumps(item,ensure_ascii=False,indent=2))
            if args.image or args.media:
                if data["is_comment"]:
                    attachment = None if args.image else db.execute("SELECT data FROM voice_comments WHERE comment=?",
                                                                     (data["comment"],)).fetchone()
                elif assets:
                    asset = args.attachment if args.attachment is not None else assets[0]["id"] if len(assets)==1 else None
                    if asset is None: p.error("请用 --attachment 选择附件编号。")
                    attachment = db.execute("SELECT data FROM post_attachments WHERE post=? AND id=? AND (?=0 OR mime LIKE 'image/%')",
                                            (source,asset,bool(args.image))).fetchone()
                else:
                    table = "video_posts" if args.media and data["has_video"] else "images"
                    attachment = db.execute(f"SELECT m.data FROM posts p JOIN {table} m ON m.post=coalesce(p.original,p.id) "
                                            "WHERE p.id=?",(data["post"],)).fetchone()
                export_media(attachment,args.media or args.image)
        elif args.command == "resolve":
            resolve_report(db,args.id,args.action,args.reason)
        elif args.command == "tickets":
            rows = db.execute("SELECT id,body,status,reply,created FROM support ORDER BY id DESC")
            print(json.dumps([dict(r) for r in rows],ensure_ascii=False,indent=2))
        elif args.command=="reply":
            if not 1<=len(args.text.strip())<=2000:
                p.error("回复须在 1 至 2000 字之间。")
            ticket = db.execute("SELECT owner FROM support WHERE id=? AND status='open'",(args.id,)).fetchone()
            if ticket is None:
                p.error("工单不存在或已答复。")
            db.execute("UPDATE support SET status='answered',reply=? WHERE id=?",(args.text.strip(),args.id))
            record(db,"support",args.id,"reply","已通过私有工单答复")
            notice(db,ticket["owner"],None,"report",message=f"账号支持工单 #{args.id} 已答复，请在账号支持中查看。")
        db.commit()
    except ValueError as exc:
        p.error(str(exc))
    finally:
        db.close()


if __name__ == "__main__":
    main()
