import editor
import json
import post_search
import post_sharing
import secrets
import re
from media import prepare_upload, range_response
from media_policy import require_clean_post
from moderation import repeat_report
from trends import PUBLIC, WINDOW, access_stamp, index_post, rankings, topic_key
from profiles import available_name, check_name, edit_profile, validate_avatar, validate_name
from profiles import enable_link, linked_author, own_profile, public_posts, public_profile, record_view, require_context
from follows import connections, require_related, require_source, set_following
from storage import (AGREEMENT_VERSIONS, service_environment, ApiError, COMMENT_QUERY, POST_CTE, scoped_comments, select_posts, bad, comment_json, digest,
                     email_from, fetch_comment, fetch_post, media_from, missing, notice, now, oid, page,
                     page_options, password_hash, password_matches, post_json, revision, text_value, unauthorized,
                     validate_password)


def recover_key():
    return secrets.token_urlsafe(20)


def check_device(body):
    device = body.get("deviceClass", "phone")
    if device not in ("phone","tablet"):
        bad("设备类型无效。")
    return device


def new_session(db, user_id, device):
    token = secrets.token_urlsafe(32)
    db.execute("DELETE FROM sessions WHERE user_id=? AND device=?", (user_id,device))
    db.execute("INSERT INTO sessions(token,user_id,device,expires) VALUES(?,?,?,?)",
               (digest(token),user_id,device,now()+30*86400))
    row = db.execute("SELECT * FROM users WHERE id=?", (user_id,)).fetchone()
    return {"token":token,"user":own_profile(db,row)}


def anonymous(db, route, body):
    if {"camp","petAffinity","petCamp"}.intersection(body):
        bad("猫狗倾向由近期活动计算，不能手动选择。")
    email = email_from(body)
    password = validate_password(body)
    if route == "register":
        name = validate_name(body.get("name"))
        # Local fixture clients predate the consent UI. Never infer consent for them.
        supplied = any(key in body for key in AGREEMENT_VERSIONS)
        environment = service_environment(db)
        if supplied or environment=="production":
            current = all(body.get(key) == version for key, version in AGREEMENT_VERSIONS.items())
            # A previously installed LAN client must record only what it actually showed.
            previous_dev = (environment == "development"
                            and body.get("termsVersion") in ("2026-12-17.2", "2026-12-17", "2026-11-30")
                            and body.get("termsVersion") == body.get("privacyVersion"))
            if not current and not previous_dev:
                bad("请更新应用，阅读并确认当前版本的社区条款和隐私政策。")
        code = recover_key()
        if db.execute("SELECT 1 FROM users WHERE email=?", (email,)).fetchone():
            raise ApiError(409, "email_in_use", "该邮箱已注册。")
        check_name(db,name)
        avatar = validate_avatar(body.get("avatar", ""))
        user_id = db.execute("INSERT INTO users(email,name,name_key,password,recovery,avatar) VALUES(?,?,?,?,?,?)",
                             (email,name,name.lower(),password_hash(password),digest(code),avatar)).lastrowid
        if supplied:
            db.execute("INSERT INTO agreement_receipts VALUES(?,?,?,?)",
                       (user_id,body["termsVersion"],body["privacyVersion"],now()))
        return {**new_session(db,user_id,check_device(body)), "recoveryCode":code}
    row = db.execute("SELECT * FROM users WHERE email=?", (email,)).fetchone()
    if route == "login":
        if not row or not password_matches(password,row["password"]):
            raise ApiError(401,"invalid_credentials","邮箱或密码有误。")
        return new_session(db,row["id"],check_device(body))
    key = text_value(body,"recoveryCode",100)
    if not row or not secrets.compare_digest(digest(key),row["recovery"]):
        raise ApiError(403,"invalid_recovery","邮箱或恢复码有误。")
    code = recover_key()
    db.execute("UPDATE users SET password=?,recovery=? WHERE id=?", (password_hash(password),digest(code),row["id"]))
    db.execute("DELETE FROM sessions WHERE user_id=?", (row["id"],))
    return {"recoveryCode":code}



def ensure_owner(actual, me):
    if actual != me:
        missing()


def home_updates(db, me):
    """Latest eligible publications, not the viewer's reading history or an unread count."""
    # Evaluate both the sample and the results against current visibility. A
    # hidden original must not qualify a repost or contribute to the threshold.
    rows = db.execute(POST_CTE + f"""
        , eligible AS (
            SELECT p.id,p.author,p.created,p.original FROM readable_posts p
            WHERE p.author<>:me AND {PUBLIC}
        ), watched(author) AS (
            SELECT followed FROM follows WHERE follower=:me
            UNION
            SELECT p.author FROM post_views v JOIN eligible p ON p.id=v.post
            WHERE v.viewer=:me AND v.day BETWEEN :today-29 AND :today
              AND NOT EXISTS (SELECT 1 FROM posts o WHERE o.id=p.original AND o.author=:me)
            GROUP BY p.author
            HAVING count(DISTINCT p.id)>=3 AND min(v.day)<max(v.day)
        )
        SELECT p.id,p.author,u.name,u.avatar,p.created FROM eligible p JOIN users u ON u.id=p.author
        WHERE p.author IN watched
        ORDER BY p.created DESC,p.id DESC LIMIT 40
    """, {"me":me, "today":now()//86400})
    return [{"id":str(row["id"]), "authorId":str(row["author"]), "authorName":row["name"],
             **({"authorAvatar":row["avatar"]} if row["avatar"] else {}),
             "createdAt":row["created"]} for row in rows]


def request_hash(path, body):
    try:
        return digest(json.dumps([path,body],sort_keys=True,ensure_ascii=False,separators=(",",":")))
    except UnicodeEncodeError:
        bad("请求文字包含无效的 Unicode 字符。")


def stable_write(db, me, path, body, create, fingerprint=None):
    key = text_value(body,"requestId",128)
    fingerprint = fingerprint or request_hash(path,body)
    found = db.execute("SELECT digest,target FROM requests WHERE user_id=? AND key=?", (me,key)).fetchone()
    if found:
        if found["digest"] != fingerprint:
            raise ApiError(409,"request_changed","本次重试的内容已更改，请创建新的提交。")
        return found["target"]
    target = create()
    db.execute("INSERT INTO requests VALUES(?,?,?,?)",(me,key,fingerprint,target))
    return target


def current_user(db, token, allow_suspended=False):
    session = db.execute("SELECT user_id FROM sessions WHERE token=? AND expires>?",(digest(token),now())).fetchone()
    if session is None:
        unauthorized()
    if not allow_suspended and db.execute("SELECT 1 FROM suspensions WHERE user_id=?",(session[0],)).fetchone():
        raise ApiError(403,"account_suspended","该账号已被限制使用社区。可从账号支持提交申诉或在设置中注销。")
    return session[0]


def caption(body, maximum, has_media):
    if has_media and "text" not in body:
        return ""
    return text_value(body,"text",maximum,0 if has_media else 1,True)


def prepare_request(db, method, path, body, token):
    editing = method=="PATCH" and re.fullmatch(r"/posts/(\d+)",path)
    if method!="POST" and not editing:
        return None
    is_post = (method=="POST" and path=="/posts" or editing) and ("attachments" in body or any(body.get(k) is not None for k in ("imageBase64","videoBase64")))
    is_comment = re.fullmatch(r"/posts/(\d+)/comments",path) if body.get("audioBase64") is not None else None
    if not (is_post or is_comment):
        return None
    # A concurrent identical delivery must observe its recorded request and quota
    # in the same snapshot. Release it before decoding attachments.
    db.execute("BEGIN")
    try:
        me = current_user(db,token)
        if is_post:
            editor.validate_input(body,bool(editing))
            post_row = editor.owned_post(db,me,oid(editing[1])) if editing else None
        if is_comment:
            if set(body)-{"text","audioBase64","parentId","requestId"}:
                bad("评论请求包含不支持的字段。")
            caption(body,1000,True)
            post = oid(is_comment[1])
            fetch_post(db,me,post)
            if body.get("parentId") is not None:
                fetch_comment(db,me,post,oid(body["parentId"]))
        key = text_value(body,"requestId",128)
        if db.execute("SELECT 1 FROM requests WHERE user_id=? AND key=?",(me,key)).fetchone() is not None:
            return None
        if is_post:
            if editing: editor.require_version(post_row,body.get("version"))
            editor.check_limit(db,me,body,post_row)
    finally:
        db.rollback()
    if is_post and "attachments" in body:
        return editor.prepare_attachments(body)
    # Thumbnailing, provenance inspection and validation finish before the write transaction.
    return prepare_upload(body,"post" if is_post else "audio")


def api(db, method, path, query, body, token, prepared=None, range_header=None, head=False, fingerprint=None):
    if method == "GET" and path == "/health":
        return {"ok":True}
    if method == "POST" and path in ("/auth/register","/auth/login","/auth/reset"):
        return anonymous(db,path.split("/")[-1],body)
    limited_access = (method,path) in {("GET","/me"),("DELETE","/me"),("GET","/me/support"),
                                       ("POST","/me/support"),("POST","/auth/logout"),("GET","/revision")}
    me = current_user(db,token,allow_suspended=limited_access)
    if method == "GET" and path == "/revision":
        return {"revision":revision(db),"trendAccess":access_stamp(db)}
    if method == "POST" and path == "/auth/logout":
        db.execute("DELETE FROM sessions WHERE token=?", (digest(token),))
        return {}
    if path == "/me/push" and method in ("PUT","DELETE"):
        session_key = digest(token)
        if method == "DELETE":
            db.execute("DELETE FROM push_registrations WHERE session_token=?",(session_key,))
            return {}
        platform, device_token = body.get("platform"), body.get("token")
        if platform not in ("apns","fcm") or not isinstance(device_token,str):
            bad("通知设备注册信息无效。")
        pattern = r"[0-9a-fA-F]{32,256}" if platform == "apns" else r"[A-Za-z0-9_.:%=+-]{16,4096}"
        if not re.fullmatch(pattern,device_token):
            bad("通知设备令牌格式无效。")
        if platform == "apns":
            device_token = device_token.lower()
        if not db.execute("SELECT 1 FROM push_registrations WHERE session_token=? AND platform=? AND device_token=?",
                          (session_key,platform,device_token)).fetchone():
            db.execute("DELETE FROM push_registrations WHERE session_token=? OR (platform=? AND device_token=?)",
                       (session_key,platform,device_token))
            db.execute("INSERT INTO push_registrations(session_token,platform,device_token) VALUES(?,?,?)",
                       (session_key,platform,device_token))
        return {}
    if path == "/me/name-availability" and method == "GET":
        return {"available":available_name(db,validate_name(query.get("name")),me)}
    if path == "/me":
        if method == "PATCH":
            edit_profile(db,me,body)
        if method == "DELETE":
            stored = db.execute("SELECT password FROM users WHERE id=?", (me,)).fetchone()[0]
            if not password_matches(validate_password(body),stored):
                raise ApiError(403,"incorrect_password","当前密码有误。")
            db.execute("DELETE FROM users WHERE id=?", (me,))
            return {}
        if method in ("GET","PATCH"):
            return own_profile(db,db.execute("SELECT * FROM users WHERE id=?", (me,)).fetchone())
    if path in ("/me/following","/me/followers") and method == "GET":
        return connections(db,me,path == "/me/following",query)
    match = re.fullmatch(r"/users/([0-9]+)/follow",path)
    if match and method in ("PUT","DELETE"):
        return set_following(db,me,oid(match[1]),method=="PUT",body)
    if path == "/me/support":
        if method == "POST":
            text = text_value(body,"text",2000)
            result = db.execute("INSERT INTO support(owner,body,created) VALUES(?,?,?)",(me,text,now()))
            return {"id":str(result.lastrowid)}
        if method == "GET":
            rows = db.execute("SELECT * FROM support WHERE owner=? ORDER BY id DESC",(me,))
            return {"items":[{"id":str(r["id"]),"text":r["body"],"status":r["status"],
                              "reply":r["reply"],"createdAt":r["created"]} for r in rows]}
    if path == "/me/profile-link":
        if method == "POST":
            return enable_link(db,me)
        if method == "DELETE":
            db.execute("DELETE FROM profile_links WHERE owner=?",(me,))
            return {}
    match = re.fullmatch(r"/profiles/([A-Za-z0-9_-]{43})(/posts)?",path)
    if match and method == "GET":
        author = linked_author(db,me,match[1])
        return public_posts(db,me,author,query) if match[2] else public_profile(db,me,author)
    match = re.fullmatch(r"/posts/(\d+)/view",path)
    if match and method == "PUT":
        if body:
            bad("浏览记录由当前登录设备提交。")
        record_view(db,me,oid(match[1]))
        return {}
    if path == "/me/posts" and method == "GET":
        return public_posts(db,me,me,query)
    match = re.fullmatch(r"/users/(\d+)(/posts)?",path)
    if match and method == "GET":
        author = oid(match[1])
        if "postId" in query:
            require_context(db,me,author,oid(query["postId"]))
        else:
            require_related(db,me,author)
        if match[2]:
            return public_posts(db,me,author,query)
        return public_profile(db,me,author)
    if path == "/trends" and method == "GET":
        return rankings(db,me)
    if method=="POST" and path=="/posts/quote":
        if set(body)-{"kind","postId","version"}: bad("发布次数查询字段无效。")
        target = editor.owned_post(db,me,oid(body["postId"])) if body.get("postId") is not None else None
        if target and "version" in body: editor.require_version(target,body["version"])
        return editor.quote(db,me,body.get("kind",target["kind"] if target else "standard"),target)
    if path == "/posts":
        if method == "GET":
            cursor, limit = page_options(query)
            term = query.get("q","").strip()
            if len(term)>120:
                bad("搜索文字不能超过 120 个字符。")
            clauses = []
            params = {"me":me,"n":limit+1}
            if cursor is not None:
                clauses.append("p.id<:cursor")
                params["cursor"] = cursor
            if query.get("mine") == "1":
                clauses.append("p.author=:me")
            if "topic" in query:
                topic = topic_key(query["topic"])
                if not 1<=len(topic)<=80:
                    bad("话题名称无效。")
                clauses.extend([PUBLIC,"p.created>=:cutoff",
                                "EXISTS(SELECT 1 FROM post_topics t WHERE t.post IN (p.id,coalesce(p.original,p.id)) AND t.key=:topic)"])
                params.update(topic=topic,cutoff=now()-WINDOW)
            sources = ""
            if term:
                # Connections are request-local. Filter readable originals and
                # reposts before cursor pagination, including both display names.
                db.create_function("search_post", 6, post_search.matcher(term), deterministic=True)
                sources = """JOIN users writer ON writer.id=p.author
                             LEFT JOIN posts root ON root.id=p.original
                             LEFT JOIN users creator ON creator.id=root.author"""
                clauses.append("""search_post(p.body, root.body, coalesce(root.article_title,p.article_title),
                                   coalesce(root.article_lead,p.article_lead), writer.name, creator.name)""")
            selection = sources+(" WHERE "+" AND ".join(clauses) if clauses else "")+" ORDER BY p.id DESC LIMIT :n"
            rows = db.execute(select_posts(selection)+" ORDER BY p.id DESC",params).fetchall()
            result = {**page(rows,limit,post_json),"revision":revision(db),"trendAccess":access_stamp(db)}
            if not clauses:
                result["homeUpdates"] = home_updates(db,me)
            return result
        if method == "POST":
            post = stable_write(db,me,path,body,lambda:editor.write_post(db,me,body,prepared),fingerprint)
            return post_json(fetch_post(db,me,post))
    share = re.fullmatch(r"/posts/(\d+)/share-link", path)
    if share and method == "POST":
        return post_sharing.create_link(db, me, oid(share[1]), body)
    detail = re.fullmatch(r"/posts/(\d+)/detail", path)
    if detail and method == "GET":
        post = oid(detail[1])
        item = post_json(fetch_post(db, me, post))
        selected = (comment_json(fetch_comment(db, me, post, oid(query["selected"])))
                    if "selected" in query else None)
        comments = api(db, "GET", f"/posts/{post}/comments", query, {}, token)
        return {"revision":revision(db), "trendAccess":access_stamp(db),
                "post":item, "comments":comments, "selected":selected}
    match = re.fullmatch(r"/posts/(\d+)(?:/(repost|reaction|comments)(?:/(\d+)(/reaction)?)?)?",path)
    if match:
        post = oid(match[1])
        target = fetch_post(db,me,post)
        action = match[2]
        if not action:
            if method == "GET":
                return post_json(target)
            ensure_owner(target["author"],me)
            if method == "PATCH":
                if set(body)=={"visibility"}:
                    visibility = editor.validate_visibility(body)
                    if visibility == "public":
                        require_clean_post(db, target["original"] or post, repost=bool(target["original"]))
                    db.execute("UPDATE posts SET visibility=?,version=version+1 WHERE id=? AND visibility!=?",
                               (visibility,post,visibility))
                else:
                    stable_write(db,me,path,body,lambda:editor.write_post(db,me,body,prepared,target),fingerprint)
                return post_json(fetch_post(db,me,post))
            if method == "DELETE":
                db.execute("DELETE FROM posts WHERE id=?",(post,))
                return {}
        if action == "repost" and method == "POST" and not match[3]:
            def create_repost():
                if set(body)-({"text","requestId","kind"} | editor.ORIGIN_KEYS): bad("转发参数无效。")
                if body.get("kind","standard") != "standard": bad("转发使用短动态名额。")
                editor.validate_origin(body)
                commentary = text_value({"text":body.get("text","")},"text",editor.SHORT_LIMIT,0,True)
                original = target["original"] or post
                source = fetch_post(db,me,original)
                if target["review_status"] != "published" or source["review_status"] != "published":
                    raise ApiError(409,"moderation_pending","此内容正在审核，暂不可转发。")
                if target["visibility"] != "public" or source["visibility"] != "public":
                    raise ApiError(403,"restricted_post","仅可转发公开帖子。")
                require_clean_post(db, original, repost=True)
                created = editor.now()
                editor.check_limit(db,me,body,at=created)
                result = db.execute("""INSERT INTO posts(author,body,visibility,original,created,device_model,location_city)
                                       VALUES(?,?,'public',?,?,?,?)""",
                                    (me,commentary,original,created,body.get("deviceModel"),body.get("locationCity")))
                editor.record_publication(db,me,result.lastrowid,"standard",created)
                index_post(db,result.lastrowid,commentary)
                notice(db,source["author"],me,"repost",original)
                return result.lastrowid
            new_id = stable_write(db,me,path,body,create_repost)
            return post_json(fetch_post(db,me,new_id))
        if action == "reaction" and not match[3] and method == "PUT":
            return react(db,me,post,None,target["author"],body)
        if action == "comments":
            if match[3]:
                cid = oid(match[3])
                row = fetch_comment(db,me,post,cid)
                if match[4] and method == "PUT":
                    return react(db,me,post,cid,row["author"],body)
                if not match[4] and method == "GET":
                    return comment_json(row)
                if not match[4] and method == "DELETE":
                    if me not in (row["author"],target["author"]):
                        missing()
                    db.execute("DELETE FROM comments WHERE id=?", (cid,))
                    return {}
            elif method == "GET":
                cursor, limit = page_options(query)
                rows = db.execute(COMMENT_QUERY+" WHERE c.post=:post AND (:cursor IS NULL OR c.id>:cursor) "
                                  "ORDER BY c.id LIMIT :n",{"me":me,"post":post,"cursor":cursor,"n":limit+1}).fetchall()
                return page(rows,limit,comment_json)
            elif method == "POST":
                def create_comment():
                    if set(body) - {"text","audioBase64","parentId","requestId"}:
                        bad("评论请求包含不支持的字段。")
                    text = caption(body,1000,prepared is not None)
                    parent = None if body.get("parentId") is None else oid(body["parentId"])
                    if target["visibility"]=="public" and target["review_status"]!="published":
                        raise ApiError(409,"moderation_pending","帖子通过审核后可评论。")
                    parent_row = fetch_comment(db,me,post,parent) if parent else None
                    if parent_row and parent_row["review_status"]!="published":
                        raise ApiError(409,"moderation_pending","评论通过审核后可回复。")
                    recipient = parent_row["author"] if parent_row else target["author"]
                    cid = db.execute("INSERT INTO comments(post,author,body,parent,created) VALUES(?,?,?,?,?)",
                                     (post,me,text,parent,now())).lastrowid
                    if prepared is not None:
                        db.execute("INSERT INTO voice_comments VALUES(?,?,?,?)",(cid,prepared.mime,prepared.duration,prepared.data))
                    else:
                        notice(db,recipient,me,"comment" if parent is None else "reply",post,cid)
                    return cid
                cid = stable_write(db,me,path,body,create_comment,fingerprint)
                return comment_json(fetch_comment(db,me,post,cid))
    match = re.fullmatch(r"/media/(\d+)/items/(\d+)(/thumbnail)?",path)
    if match and method=="GET":
        source = fetch_post(db,me,oid(match[1]))
        item = oid(match[2])
        row = db.execute("SELECT id FROM post_attachments WHERE id=? AND post=?",(item,source["original"] or source["id"])).fetchone()
        if row is None: missing()
        if match[3]:
            thumb = db.execute("SELECT preview FROM post_attachments WHERE id=? AND preview IS NOT NULL",(item,)).fetchone()
            if thumb is None: missing()
            return "image/jpeg",thumb[0]
        return range_response(db,"post_attachments","id",item,range_header,head)
    match = re.fullmatch(r"/media/(\d+)/(video|audio/(\d+))",path)
    if match and method=="GET":
        post = oid(match[1])
        if match[2]=="video":
            source = fetch_post(db,me,post)
            return range_response(db,"video_posts","post",source["original"] or post,range_header,head)
        cid = oid(match[3])
        fetch_comment(db,me,post,cid)
        return range_response(db,"voice_comments","comment",cid,range_header,head)
    match = re.fullmatch(r"/media/(\d+)(/thumbnail)?",path)
    if match and method == "GET":
        media_select = ("SELECT 'image/jpeg' AS mime, i.data FROM readable_posts p JOIN thumbnails i "
                        if match[2] else "SELECT i.mime,i.data FROM readable_posts p JOIN images i ")
        row = db.execute(POST_CTE+media_select+"ON i.post=COALESCE(p.original,p.id) WHERE p.id=:id AND i.data IS NOT NULL",{"me":me,"id":oid(match[1])}).fetchone()
        if row is None:
            missing()
        return (row["mime"],row["data"])
    if path == "/notifications" and method == "GET":
        cursor, limit = page_options(query)
        rows = db.execute(NOTICE_QUERY+" AND (:cursor IS NULL OR n.id<:cursor) ORDER BY n.id DESC LIMIT :n",
                          {"me":me,"cursor":cursor,"n":limit+1}).fetchall()
        return page(rows,limit,notification_json)
    match = re.fullmatch(r"/notifications/(\d+)",path)
    if match and method == "GET":
        row = fetch_notification(db,me,oid(match[1]))
        if row is None:
            missing()
        return notification_json(row)
    match = re.fullmatch(r"/notifications/(\d+)/read",path)
    if match and method == "POST":
        nid = oid(match[1])
        if fetch_notification(db,me,nid) is None:
            missing()
        db.execute("UPDATE notifications SET seen=1 WHERE id=? AND recipient=?",(nid,me))
        db.execute("DELETE FROM push_outbox WHERE notification=?",(nid,))
        return {}
    if path == "/reports" and method == "POST":
        if "userId" in body:
            subject = oid(body["userId"])
            if subject==me:
                bad("无法举报自己的主页。")
            require_source(db,me,subject,{k:v for k,v in body.items() if k not in ("userId","reason")})
            reason = text_value(body,"reason",500)
            prior = db.execute("SELECT r.id,r.reason FROM reports r JOIN profile_reports p ON p.report=r.id "
                               "WHERE p.subject=? AND r.reporter=? AND r.status='open' LIMIT 1",(subject,me)).fetchone()
            if prior:
                return repeat_report(db,prior,reason)
            rid = db.execute("INSERT INTO reports(reporter,is_comment,reason,created) VALUES(?,0,?,?)",(me,reason,now())).lastrowid
            db.execute("INSERT INTO report_subjects VALUES(?,?)",(rid,subject))
            # Do not retain another copy of an uploaded photo in a report.
            avatar = db.execute("SELECT avatar FROM users WHERE id=?", (subject,)).fetchone()[0]
            db.execute("""INSERT INTO profile_reports(report,subject,reported_name,reported_bio,reported_city,
                       reported_website,reported_avatar_digest) SELECT ?,id,name,bio,city,website,?
                       FROM users WHERE id=?""", (rid,digest(avatar) if avatar else None,subject))
            return {"id":str(rid)}
        post = oid(body.get("postId"))
        cid = None if body.get("commentId") is None else oid(body["commentId"])
        reported = fetch_post(db,me,post)
        if cid:
            fetch_comment(db,me,post,cid)
        reason = text_value(body,"reason",500)
        edition = None if cid else reported
        if edition and edition["original"] and not edition["body"]:
            edition = fetch_post(db,me,edition["original"])
        prior = db.execute("SELECT r.id,r.reason FROM reports r LEFT JOIN reported_editions e ON e.report=r.id "
                           "WHERE r.reporter=? AND r.post=? AND r.comment IS ? AND r.status='open' "
                           "AND (e.report IS NULL OR (e.post=? AND e.version=?)) LIMIT 1",
                           (me,post,cid,edition["id"] if edition else None,edition["version"] if edition else None)).fetchone()
        if prior:
            return repeat_report(db,prior,reason)
        report = db.execute("INSERT INTO reports(reporter,post,comment,is_comment,reason,created) VALUES(?,?,?,?,?,?)",
                            (me,post,cid,bool(cid),reason,now()))
        if edition:
            db.execute("INSERT INTO reported_editions VALUES(?,?,?)",(report.lastrowid,edition["id"],edition["version"]))
            subject = edition["author"]
        else:
            subject = db.execute("SELECT author FROM comments WHERE id=?",(cid,)).fetchone()[0]
        db.execute("INSERT INTO report_subjects VALUES(?,?)",(report.lastrowid,subject))
        return {"id":str(report.lastrowid)}
    if path == "/blocks":
        if method == "GET":
            rows = db.execute("SELECT u.id,u.name FROM blocks b JOIN users u ON u.id=b.target WHERE b.owner=? ORDER BY u.name",(me,))
            return {"items":[{"id":str(r["id"]),"name":r["name"]} for r in rows]}
        if method == "POST":
            target = oid(body.get("userId"))
            if target == me:
                bad("无法屏蔽自己。")
            if not db.execute("SELECT 1 FROM users WHERE id=?",(target,)).fetchone():
                missing()
            db.execute("INSERT OR IGNORE INTO blocks VALUES(?,?)",(me,target))
            return {}
    match = re.fullmatch(r"/blocks/(\d+)",path)
    if match and method == "DELETE":
        db.execute("DELETE FROM blocks WHERE owner=? AND target=?",(me,oid(match[1])))
        return {}
    missing()


NOTICE_QUERY = POST_CTE + scoped_comments(
    "c.post IN (SELECT post FROM notifications WHERE recipient=:me AND comment IS NOT NULL)") + """
SELECT n.*,actor.name,actor.avatar FROM notifications n LEFT JOIN users actor ON actor.id=n.actor
WHERE n.recipient=:me AND (n.kind='report' OR (n.actor NOT IN hidden AND n.post IN (SELECT id FROM readable_posts)
AND (n.comment IS NULL OR n.comment IN (SELECT id FROM readable_comments))))
"""


def fetch_notification(db, me, notification_id):
    return db.execute(NOTICE_QUERY+" AND n.id=:id",{"me":me,"id":notification_id}).fetchone()


def notification_json(n):
    message = n["message"]
    if n["kind"] in ("like","dislike"):
        subject = "评论" if n["comment"] else "贴文"
        reaction = "猫猫赞" if n["kind"]=="like" else "狗狗赞"
        message = f"给你的{subject}点了{reaction}"
    return {"id":str(n["id"]), "actorName":n["name"] or "cats&dogs 社区", "kind":n["kind"],
            **({"actorAvatar":n["avatar"]} if n["avatar"] and n["kind"] != "report" else {}),
            "postId":str(n["post"]) if n["post"] else None, "commentId":str(n["comment"]) if n["comment"] else None,
            "createdAt":n["created"],"read":bool(n["seen"]),"message":message}


def react(db, me, post, cid, author, body):
    value = body.get("value")
    if set(body)!={"value"} or type(value) != int or value not in (-1,0,1):
        bad("请选择猫猫赞、狗狗赞或取消点赞。")
    # Both snapshots are protected by the request's BEGIN IMMEDIATE lock.
    base = revision(db)
    table, rid = ("post_votes",post) if cid is None else ("comment_votes",cid)
    previous = db.execute(f"SELECT value FROM {table} WHERE target=? AND user_id=?",(rid,me)).fetchone()
    if (previous[0] if previous else 0) != value:
        db.execute(f"DELETE FROM {table} WHERE target=? AND user_id=?",(rid,me))
        db.execute("DELETE FROM notifications WHERE post=? AND comment IS ? AND actor=? AND kind IN ('like','dislike')",
                   (post,cid,me))
        if value:
            db.execute(f"INSERT INTO {table}(target,user_id,value,changed_at) VALUES(?,?,?,?)",(rid,me,value,now()))
            # The two historical wire names now identify the cat and dog likes.
            notice(db,author,me,"like" if value==1 else "dislike",post,cid)
    item = (comment_json(fetch_comment(db,me,post,cid)) if cid is not None
            else post_json(fetch_post(db,me,post)))
    return {**item,"reactionBaseRevision":base,"reactionRevision":revision(db)}
