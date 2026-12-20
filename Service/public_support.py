"""Public support and privacy pages, plus the local operator's anonymous ticket inbox."""
import argparse
import hashlib
import os
import re
import secrets
import time
from contextlib import closing
from html import escape
from pathlib import Path
from urllib.parse import parse_qs

from moderation import child_safety_signal
from storage import AGREEMENT_VERSIONS, ApiError, connect, email_from

RETENTION = 90 * 86400
DELETION = "/support/account-deletion"
CHILD_SAFETY = "/child-safety"
PATHS = {"/support", "/support/submit", "/support/status", "/support/delete", "/privacy", DELETION, CHILD_SAFETY}
STYLE = """*{box-sizing:border-box}html{color-scheme:light dark}body{font:1rem/1.65 -apple-system,BlinkMacSystemFont,sans-serif;margin:auto;max-width:43rem;padding:1.5rem;color:CanvasText;background:Canvas}h1{font-size:1.8rem}h2{font-size:1.2rem;margin:1.7rem 0 .45rem}a{color:LinkText}input,textarea,button{font:inherit;border:1px solid GrayText;border-radius:.5rem;padding:.6rem}input,textarea{display:block;width:100%;margin:.4rem 0 .8rem}textarea{min-height:7rem}button{cursor:pointer}form{margin:.5rem 0 1.2rem}nav{display:flex;flex-wrap:wrap;gap:.75rem 1rem}code,pre{white-space:pre-wrap;overflow-wrap:anywhere}"""

def purge(db):
    db.execute("DELETE FROM anonymous_support WHERE created<=?", (int(time.time())-RETENTION,))

def envelope(title, body):
    return ('<!doctype html><html lang="zh-Hans"><meta charset="utf-8"><meta name="viewport" '
            'content="width=device-width,initial-scale=1"><title>'+escape(title)+' · cats&amp;dogs</title><style>'+STYLE+
            '</style><header><nav aria-label="服务导航"><b>cats&amp;dogs</b><a href="/support">联系支持</a>'
            '<a href="/privacy">隐私政策</a><a href="/child-safety">儿童安全</a></nav></header>'
            '<main><h1>'+escape(title)+'</h1>'+body+'</main></html>')

def contact_details():
    operator = os.environ.get("CATS_DOGS_OPERATOR", "").strip()
    email = os.environ.get("CATS_DOGS_SUPPORT_EMAIL", "").strip()
    if not re.fullmatch(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}", email):
        email = ""
    return operator, email

def contact():
    operator, email = contact_details()
    parts = []
    if operator:
        parts.append("运营方："+escape(operator))
    if email:
        parts.append('<a href="mailto:'+escape(email,quote=True)+'">'+escape(email)+'</a>')
    return "<p>"+" · ".join(parts)+"</p>" if parts else ""

def policy():
    privacy = escape(AGREEMENT_VERSIONS["privacyVersion"])
    terms = escape(AGREEMENT_VERSIONS["termsVersion"])
    return envelope("隐私政策", contact()+f"""
<p>应用内隐私政策版本 {privacy} · 社区条款版本 {terms}</p>
<p>注册时，我们把你确认的两份文件的版本和同意时间与账号关联，用于核对注册时的约定。永久注销账号后，当前服务数据库会一并删除这份同意记录。</p>
<p>本政策适用于 cats&amp;dogs 社区、个人主页和用户支持服务。</p>
<p>即使已经卸载应用，也可直接<a href="/support/account-deletion">申请删除账号和关联数据</a>。网页申请使用注册邮箱定位账号，交由支持人员核实处理。</p>
<h2>账号、帖子和互动</h2><p>我们使用邮箱、密码的校验值、账号标识及恢复凭证的校验值提供登录和账号恢复。昵称、头像、个人简介、选填的城市和个人网站、公开帖子、评论、关注人数和关注者人数会对有权访问的读者显示。头像可使用默认造型。自选照片在本机裁剪，注册或保存资料时仅提交裁剪后的头像。服务保存你提交的文字、图像、视频、录音和互动，以便跨设备使用。服务记录每个账号的发帖时间和次数。短动态和转发合计每天最多 3 条，长篇每周最多 1 篇。按 UTC 每天零点和每周一零点分别重置，剩余次数不结转。编辑已发内容不占次数，删除后已用次数仍会保留。注销账号时一并清理本服务内与该账号关联的这些记录。公开主页显示汇总评分。只有本人能浏览完整的关注和关注者列表。双方能查看彼此的关注状态，屏蔽会解除双方的关注。</p>
<h2>公开贴文分享</h2><p>读者分享公开贴文或复制贴文链接时，会生成无需登录即可访问的页面，包含原作者昵称、发布时间、正文、长文标题与导语、转发者昵称和转发文字，也可能显示署名图片预览。页面不提供头像、原始媒体文件、设备型号、定位信息或评论。编辑、删除贴文或转为私密后，原链接失效。第三方平台可能保留已收到的卡片、截图或缓存。</p>
<h2>发帖设备与城市</h2><p>新帖和转发会显示发布设备型号和发布时间。你可以单次添加城市，或开启「自动添加城市」，允许应用在写新帖或转发时请求前台大致定位来识别城市。自动添加默认关闭，可随时关闭。你可以在发表前移除城市，也可以拒绝定位并继续发帖。社区服务收到的是城市名称，位置信息随该帖向有权阅读的人展示。城市与型号在编辑正文时保留，删除帖子会同时清除这两项。旧帖没有来源信息时保留原样。</p>
<h2>媒体来源、听写与翻译</h2><p>你可选择要发布的图像、视频或录音。禁止发布或转发全部或部分由 AI 生成的图片或视频，私密帖子也适用。设备在转换照片格式前会检查可读的来源信息。服务在移除位置、设备等元数据前，检查上传文件内的 IPTC 声明及 C2PA 凭据，也会核对已标记历史附件的相同副本。识别后将拒绝整篇发布，拒绝的原件及其新指纹不会入库。历史作品保留原有来源提示。公开图片、视频和语音评论由获授权的审核人员查看或收听，审核通过后向其他社区用户展示。私密帖转为公开时会重新检查审核状态。</p>
<p>在「我 → 设置 → AI 与语言」可管理编辑器写作辅助、翻译与语音转写。兼容设备使用 Apple 或 Google 提供的功能，可能需要先下载系统语言资源。写作草稿及待转写的录音不会为此发送给 cats&amp;dogs。关闭这些功能后，你可以继续查看原文、播放原音和手动编辑。Google ML Kit 在 Android 设备上处理输入，并会向 Google 发送 SDK 性能和使用统计。发布语音评论时，cats&amp;dogs 才接收你确认提交的录音和可选配文。关闭创作辅助功能不会关闭媒体检查。可以通过帖子举报疑似 AI 生成的图片或视频，或通过支持渠道说明误判。<a href="https://developers.google.com/ml-kit/terms#privacy">Google ML Kit 隐私说明</a></p>
<p>草稿保存在本机。发布或保存已发内容的修改时，应用才会提交新正文及附件。清理缓存时保留草稿。</p>
<h2>有效阅读与互动</h2><p>服务保留最近 30 个 UTC 自然日的有效阅读日期、账号和帖子关联，包括在首页停留阅读和查看详情。我们用这些记录去重并计算参与评分。具体阅读明细不会出现在公开个人资料中。猫猫赞和狗狗赞都表示喜欢，在贴文评分和综合热榜中同等计分，猫系榜和狗系榜分别汇总两类赞。每条贴文或评论只能选择一种赞，可以切换或取消。</p>
<h2>你的猫狗倾向</h2><p>服务按最近 30 个 UTC 自然日内你对公开内容的有效活动计算猫狗倾向。有效阅读、发表原创贴文和送出猫猫赞计入猫猫一侧，转发、在他人的作品下评论或回复和送出狗狗赞计入狗狗一侧。服务会去重，排除自刷、已撤回或不可见的互动。只有你能在个人资料中看到自己的比例、样本数和阵营。结果随活动变化，不能手动选择。服务按需计算，不另存阵营，不使用 AI，也不会用该结果决定评分或热榜。</p>
<h2>系统通知</h2><p>开启系统通知时，服务会保存设备推送标识。iOS 通过 Apple 的 APNs 投递，已配置推送的 Android 版本通过 Google 的 FCM 投递。你可以在系统设置中关闭通知。</p>
<h2>保存、删除和支持</h2><p>你可以在帖子详情或自己的帖子列表管理内容，在「我」管理关注、主页分享及账号。在「我」的账号设置中确认注销，会删除本服务当前账号的资料、会话、帖子、评论、附件、关注关系及发布次数记录。应用会清理本机的该会话草稿。处理举报时，获授权人员会查看举报理由、被举报的内容及其关联附件。举报主页时会保存当时的昵称、简介、城市、个人网站和头像校验值，用于复核。服务记录处置时间、处理对象、操作和理由，以便核查或处理申诉。未登录支持工单单独保存，你可以凭回执查看或删除，其在线保存期最长为 90 天。</p>
<p>我们不使用广告追踪。如需查询或删除资料、提出版权或安全问题，或无法登录，请使用<a href="/support">公开支持渠道</a>，并保留你的查询回执。请勿发送密码、恢复码、证件或其他敏感信息。</p>""")

def support_home():
    return envelope("联系支持",contact()+"""
<h2><a href="/child-safety">儿童安全标准与举报</a></h2>
<p>如有儿童处于紧迫危险，请先联系当地紧急救援部门。请勿下载或转发疑似侵害儿童的材料。</p>
<h2><a href="/support/account-deletion">删除 cats&amp;dogs 账号和关联数据</a></h2>
<p>无需登录或重新安装应用。若只想删除部分数据，请在下方说明需要删除的内容。</p>
<p>可在这里报告安全问题、提出隐私请求或寻求账号帮助。提交后会收到一枚回执，用它查看工作人员回复。请保存回执并仅自己持有。</p>
<form method="post" action="/support/submit"><label for="m">问题说明</label>
<textarea id="m" name="message" required maxlength="2000" placeholder="可附帖子编号或发生时间。请勿填写密码和恢复码。"></textarea><button>提交工单</button></form>
<h2>查看回复或删除工单</h2><form method="post" action="/support/status"><label for="r">支持回执</label>
<input id="r" name="receipt" required maxlength="80" autocomplete="off" spellcheck="false"><button>查询工单</button></form>""")

def deletion_page():
    return envelope("删除账号和关联数据",contact()+"""
<p>无需登录或安装应用即可申请删除 cats&amp;dogs 账号。只填写注册邮箱，支持人员将根据申请核实账号归属。请妥善保管回执，凭回执在<a href="/support">支持页</a>查询后续步骤或处理结果。</p>
<p>请勿提供密码、恢复码、验证码、证件或其他敏感信息。提交申请不会立即删除账号。</p>
<form method="post" action="/support/account-deletion">
<label for="email">注册邮箱</label><input id="email" name="email" type="email" required maxlength="254" autocomplete="email">
<button>申请删除账号和关联数据</button></form>
<h2>删除范围与保留期限</h2>
<p>账号删除后无法恢复。账号资料、登录会话、发布的帖子、评论、附件、互动记录、关注关系及发布次数记录会一并清除。</p>
<p>本次申请作为独立支持工单保存，包含提交的邮箱和工单回复，在线保留最长 90 天。可凭回执提前删除工单。提前删除将使支持人员无法继续依据该工单处理申请。</p>
<p>已登录的用户也可从应用的「我」进入账号设置或账号与隐私，选择「删除账号」并确认。更多信息见<a href="/privacy">隐私政策</a>。</p>""")

def child_safety_page():
    return envelope("儿童安全标准与举报", contact()+"""
<p><strong>如有儿童处于紧迫危险，请先联系当地紧急救援部门。</strong>本表单不能提供紧急救援。</p>
<h2>禁止儿童性虐待与性剥削</h2>
<p>cats&amp;dogs 禁止任何形式的儿童性虐待与性剥削（CSAE），禁止制作、上传、索取、传播或推广儿童性虐待材料（CSAM）。禁止诱骗、胁迫、性勒索或贩运未成年人。规则适用于账号资料、贴文、转发、评论、图片、视频和语音。</p>
<h2>如何举报</h2>
<p>可在应用内从贴文、评论或作者主页的菜单举报。有补充说明框时，请写明“儿童安全”。也可使用应用内的客服功能，或在下方直接提交文字线索，无需登录。</p>
<p>仅提供贴文或举报编号、发现时间和简要情况。请勿下载、复制或转发可疑材料，也不要提交相关链接、未成年人的身份信息、密码或验证码。</p>
<form method="post" action="/child-safety">
<label for="concern">儿童安全线索</label>
<textarea id="concern" name="message" maxlength="2000" required></textarea>
<button>提交儿童安全举报</button></form>
<h2>核实与处理</h2>
<p>此表单会把线索标为优先处理。经核实的违规内容应予移除，相关账号可被限制使用。已确认的儿童性虐待材料应按适用法律向美国国家失踪与受虐儿童中心（NCMEC）或相应地区主管机构报告。</p>
<p>请妥善保管回执，在<a href="/support">支持页</a>查询回复或删除工单。网页工单在线保留最长 90 天。更多信息见<a href="/privacy">隐私政策</a>。</p>""")

def receipt_hash(value):
    return hashlib.sha256(value.encode()).hexdigest()

def process(db, path, fields):
    if path in ("/support/submit", DELETION, CHILD_SAFETY):
        if path == DELETION:
            try:
                email = email_from(fields)
            except ApiError:
                return 400,envelope("请输入有效的注册邮箱",'<a href="/support/account-deletion">返回填写</a>')
            # Public requests go to the operator. Do not expose account existence
            # or treat possession of an address or ticket as proof of identity.
            message = "申请删除账号和关联数据。请先核实账号归属。注册邮箱 " + email
            title = "已收到删除申请"
            next_step = "请保存回执，查询核实步骤。账号尚未删除。"
        else:
            message = fields.get("message", "").strip()
            if not 1 <= len(message) <= 2000:
                link = CHILD_SAFETY if path == CHILD_SAFETY else "/support"
                return 400,envelope("请补充问题说明",f'<p>可输入 1 至 2000 字。</p><a href="{link}">返回填写</a>')
            title, next_step = "工单已收到", "请保存回执，之后可查询工作人员回复。"
            if path == CHILD_SAFETY:
                title = "已收到儿童安全举报"
                message = "【儿童安全】" + message
        receipt = secrets.token_urlsafe(24)
        db.execute("INSERT INTO anonymous_support(receipt_hash,message,created) VALUES(?,?,?)",
                   (receipt_hash(receipt),message,int(time.time())))
        return 201,envelope(title,'<p>'+next_step+'</p><code>'+receipt+'</code><p><a href="/support">查询工单</a></p>')
    receipt = fields.get("receipt","").strip()
    ticket = db.execute("SELECT id,message,reply FROM anonymous_support WHERE receipt_hash=? AND created>?",
                        (receipt_hash(receipt),int(time.time())-RETENTION)).fetchone()
    if ticket is None:
        return 404,envelope("找不到这张工单","<p>请核对回执。已删除或到期的工单无法查询。</p>")
    if path == "/support/delete":
        db.execute("DELETE FROM anonymous_support WHERE id=?", (ticket["id"],))
        return 200,envelope("工单已删除","<p>这张回执已失效。</p>")
    reply = escape(ticket["reply"] or "等待工作人员回复。")
    return 200,envelope("工单进度","<h2>你的问题</h2><pre>"+escape(ticket["message"])+"</pre><h2>回复</h2><pre>"+reply+
                        '</pre><form action="/support/delete" method="post"><input type="hidden" name="receipt" value="'+
                        escape(receipt,quote=True)+'"><button>永久删除这张工单</button></form>')

def serve(handler, path):
    method = handler.command
    pages = {"/support": support_home, "/privacy": policy, DELETION: deletion_page, CHILD_SAFETY: child_safety_page}
    if method in ("GET","HEAD") and path in pages:
        status, html = 200, pages[path]()
    elif method=="POST" and path in ("/support/submit","/support/status","/support/delete",DELETION,CHILD_SAFETY):
        size = handler.headers.get("Content-Length","")
        if (not size.isdecimal() or len(size)>5 or int(size)>30000 or handler.headers.get("Transfer-Encoding")
                or handler.headers.get_content_type()!="application/x-www-form-urlencoded"):
            status, html = 400,envelope("无法读取表单",'<a href="/support">返回支持</a>')
        else:
            handler.server.check_attempt("help:"+handler.client_address[0])
            try:
                form = parse_qs(handler.rfile.read(int(size)).decode(),max_num_fields=3)
                fields = {key: values[0] for key,values in form.items() if len(values)==1}
            except (ValueError,UnicodeError):
                fields = {}
            with closing(connect(handler.server.db_path)) as db:
                status,html = process(db,path,fields)
    else:
        status,html = 405,envelope("此操作不可用",'<a href="/support">前往支持</a>')
    encoded = html.encode()
    handler.send_response(status)
    for key,value in {"Content-Type":"text/html; charset=utf-8","Content-Length":str(len(encoded)),
                      "Cache-Control":"no-store","Referrer-Policy":"no-referrer","X-Content-Type-Options":"nosniff",
                      "Content-Security-Policy":"default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"}.items():
        handler.send_header(key,value)
    handler.end_headers()
    if method!="HEAD": handler.wfile.write(encoded)

def main():
    parser = argparse.ArgumentParser(description="处理无账号支持工单")
    parser.add_argument("--db",required=True,type=Path)
    commands = parser.add_subparsers(dest="action",required=True)
    pending = commands.add_parser("list")
    pending.add_argument("--check-urgent",action="store_true",help="Exit 2 for open priority tickets")
    read = commands.add_parser("show")
    read.add_argument("id",type=int)
    reply = commands.add_parser("reply")
    reply.add_argument("id",type=int)
    reply.add_argument("text")
    args = parser.parse_args()
    if not args.db.is_file(): parser.error("数据库不存在。")
    if args.db.stat().st_uid != os.geteuid():
        parser.error("请使用拥有此数据库的支持人员账号。")
    with closing(connect(args.db)) as db:
        purge(db)
        if args.action=="list":
            db.create_function("safety_signal", 1, child_safety_signal)
            urgent = False
            for row in db.execute("SELECT id,created,safety_signal(message) urgent FROM anonymous_support "
                                  "WHERE reply='' ORDER BY urgent DESC,created,id"):
                urgent |= bool(row["urgent"])
                print(row["id"],row["created"],"urgent" if row["urgent"] else "normal")
            if args.check_urgent and urgent:
                parser.exit(2)
        elif args.action=="show":
            row = db.execute("SELECT message,reply FROM anonymous_support WHERE id=?",(args.id,)).fetchone()
            if row is None: parser.error("工单不存在。")
            print(row["message"],row["reply"],sep="\n")
        elif not args.text.strip() or len(args.text)>4000 or not db.execute(
            "UPDATE anonymous_support SET reply=? WHERE id=?", (args.text.strip(),args.id)).rowcount:
            parser.error("请输入有效工单编号和 1 至 4000 字的回复。")

if __name__=="__main__":
    main()
