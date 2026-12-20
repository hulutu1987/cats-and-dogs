# 社区内容审核与值班处置

公开图片、视频和语音评论须经人工检查后才会分发。发布正文、评论、昵称、简介、城市和个人网站先经过文字规则，匹配明确的骚扰、威胁、性剥削、隐私侵犯或诈骗短语时返回 422。文字规则覆盖有限，用户仍可举报漏过的内容。AI 可辅助编辑文字、翻译和转写语音。禁止发布或转发全部或部分由 AI 生成的图片、视频。已识别的附件由服务直接拦截，审核员也无法批准已记录生成声明的历史待审作品。[Apple App Review Guidelines 1.2](https://developer.apple.com/app-store/review/guidelines/#user-generated-content)

## 图片与视频的原创要求

- 带可识别生成来源声明的投稿在入库和计费前整篇拒绝。查看用户反馈时，应提示移除违规附件、重新选择自己的原作或通过客服申请复核。无需索要账号密码、恢复码或完整设备相册。
- 没有声明不能证明内容是实拍。公开图片、视频继续人工预审。用户可举报疑似 AI 生成的画面。核对当前版本、素材来源及作者补充材料，确认违规后拒绝待审投稿或移除已发布内容，并记录理由。避免凭单一风格、滤镜、文件名、字幕或历史概率推测定性。
- 历史作品不批量删除，原作者可以转为私密、删除或移除已标识的附件。含违规媒体的旧帖不能继续转发、重新公开或按原样重新发布。使用系统工具润色文字、翻译原文及语音转写本身不构成违规。

## 投稿与取回

- 发帖、提交评论及重试继续使用原有接口、请求编号和资源编号。Post 和 Comment 增加 `moderationStatus`。公开投稿待审时返回 `pending`，作者可查看或删除。批准后为 `published`。审核员未上线或审核积压时，媒体继续待审。
- 待审公开内容受服务器权限约束。其他账号无法通过动态、搜索、热榜、作者主页、转发、图片、缩略图、视频分段请求、语音或通知访问。语音评论在批准后才向可访问的回复接收人投递互动通知。作者在互动通知中收到批准或拒绝的理由。
- 仅自己可见的媒体不会进入公开审核队列。改变可见范围为公开时，尚未审过的媒体进入待审。由公开改回私密或删除后，值班工具拒绝检查及批准该投稿。首次升级会把未经审核的历史图片、视频和语音加入上述保护，已有账号、作品和作者权限继续保留。
- 帖子、评论、转发可用现有 `POST /reports`。查看用户主页后也可以提交 `{userId,reason,postId}` 或 `{userId,reason,profileToken}`。服务器验证公开帖/评论来源或当前有效的主页链接，并重新检查双方屏蔽。相同账号重复提交同一对象的未结举报会得到原编号。
- 用户可在应用内立即屏蔽对方，也可以删除自己发布的帖子或评论。账号支持入口接受举报补充、申诉和账号问题。登录用户在自己的工单中读取答复。应用内以当前密码确认注销后，SQLite 外键会清除其帖子、转发、评论、图片、视频、音频、会话、推送登记、账号资料、支持工单及注册同意记录。自建审核导出、备份和人工值班记录须另行执行已公示的保留和清除安排。

## 私有值班工具

在专用服务系统账号下使用以下命令。将 `$review_db` 指向所属环境的数据库。访问以主机文件权限为边界，命令校验实际数据库归属。数据库和本地导出目录应只允许该账号访问。HTTP 不提供审批、恢复、封禁或媒体导出入口。

```sh
python3 moderate.py --db "$review_db" queue
python3 moderate.py --db "$review_db" inspect post 17 --media "$private_dir/submission-17.mp4"
python3 moderate.py --db "$review_db" review post 17 approve '已完整观看该视频并核对声音及文字，符合社区规则'
python3 moderate.py --db "$review_db" inspect comment 23 --media "$private_dir/submission-23.m4a"
python3 moderate.py --db "$review_db" review comment 23 reject '录音包含对个人的直接骚扰'
python3 moderate.py --db "$review_db" reports
python3 moderate.py --db "$review_db" report 12
python3 moderate.py --db "$review_db" resolve 12 remove '核实内容侵犯他人隐私，已撤下'
python3 moderate.py --db "$review_db" suspend 5 '已核实多次针对个人的骚扰'
python3 moderate.py --db "$review_db" tickets
python3 moderate.py --db "$review_db" reply 4 '已核对你的账号问题，具体处理如下……'
python3 moderate.py --db "$review_db" audit
```

1. `queue` 先列出有明确儿童安全线索的举报和登录用户工单，再按等待时间排序。监控输出含工单类型、编号、时间、优先级和超时标记，省略用户正文和身份。值班人员应主动核对普通队列中的人身威胁、未成年人性剥削或非自愿私密影像，按运营方的紧急流程优先处理。网页工单另由专用值班工具处理。
2. 使用 `inspect` 核对投稿正文、图像和全部音视频。应完整播放视频和录音，仅看封面或用户填写的转写不足以批准。检查性剥削与非自愿影像、暴力威胁、仇恨骚扰、暴露个人资料、欺诈和侵权等社区规则。导出文件以 0600 新建，已有路径会被拒绝。审核完成后按保留政策清理受控导出。
3. `review` 以单个数据库事务批准或拒绝当前仍然公开送审的内容。拒绝会删除实际内容、附件和相关转发或回复，并记录操作及理由。已结案后重复决策会报错。理由应简明，避免泄露举报人或个人资料。
4. `report ID --media 新文件` 可导出与举报对象直接关联的附件。举报转发时，`reportedAuthorId` 为实际内容的原作者。核实违规后 `resolve ID remove 理由` 撤下原帖及其全部转发，或删除被举报评论和回复链。对主页举报，工具展示提交时的昵称、简介；处置只清理仍与该快照一致的字段。证据不足可改用 `dismiss`，两种结果都反馈给举报人。
5. 严重或重复违规可用 `suspend 用户编号 理由` 限制整个账号。已有会话及绑定推送设备失效，公开内容和主页链接对其他人不可见。使用正确账号密码仍可重新登录以提交申诉或注销。经复核可用 `restore 用户编号 理由` 恢复社区权限。已实际删除的违规内容不会重新出现。
6. 接手积压时用 `queue --hours 24 --check-overdue` 接入值班监控。达到所选时限且仍有未完成记录时进程返回 2；队列无超时返回 0。应配置实际告警接收人、替班、支持渠道和响应时限，持续演练并从 `audit` 核对操作系统账号、时间、对象、动作及理由。24 小时为此命令的默认预警阈值，未代表已有人值班或已满足实际响应时限。

在独立开发库运行 `python3 seed.py --port 端口号` 时，内置原创图文首次提交会列出待审编号。检查并逐项批准后原样再运行脚本，脚本会复用原有帖子并补齐评论和浏览示例。

## 儿童安全

公开标准和免登录文字举报页面为 `/child-safety`。已有的应用内举报和客服入口仍有效。收到明确的儿童安全线索后，队列优先显示该案。同一人对同一未结案件补充儿童安全线索时，保留原举报编号及首次说明。自动标记只用于安排人工复核。用户只选通用原因、用其他语言或省略细节时，可能不会命中。

生产与沙盒的应用举报须分库检查。免登录网页工单进入正式库。两个命令发现未处理优先项时都会返回 2，监控须区分该状态与命令执行错误，并将告警交给已指定的值班人员。

```sh
python3 moderate.py --db "$review_db" queue --check-urgent
python3 public_support.py --db "$CATS_DOGS_LIVE_DB" list --check-urgent
```

遇疑似儿童性虐待材料时应立即交由受训且获授权的人员处理，限制继续分发，不要按常规流程下载、复制或转发材料。仅使用受控渠道记录办理所需的最少信息。核实后移除违规内容，按情况限制违规账号，并按适用法律向美国国家失踪与受虐儿童中心（NCMEC）或相应地区主管机构报告。不得把用户身份、敏感内容或私密线索写入通知、公开回复或普通监控日志。

正式运营前，须落实[Google Play 儿童安全标准](https://support.google.com/googleplay/android-developer/answer/9878809?hl=en)所要求的公开政策、指定联络人、可执行的上报程序及 Play Console 声明。代码不代替值班、处置或向主管机构报告。

## 修改过的贴文与多附件

含媒体的原帖保存新版本后重新进入待审，转发和所有附件也随原文的可见范围变化。查看 `moderate.py inspect post <帖子编号>` 可见正文、版本、每个附件的 id、顺序和 MIME。用 `--attachment <附件编号> --media <尚不存在的本地文件>` 逐项导出并审看。本次待审的版本和先前的审查可能不同。修改后已不是初版的帖子，处理时需要显式给出 `--version`；多附件通过操作必须提供全部已复核附件编号，少一项或提交过期版本都会拒绝。

```sh
python3 Service/moderate.py --db "$CATS_DOGS_REVIEW_DB" inspect post 42
python3 Service/moderate.py --db "$CATS_DOGS_REVIEW_DB" inspect post 42 --attachment 201 --media /private/path/post-42-photo.png
python3 Service/moderate.py --db "$CATS_DOGS_REVIEW_DB" inspect post 42 --attachment 202 --media /private/path/post-42-clip.mp4
python3 Service/moderate.py --db "$CATS_DOGS_REVIEW_DB" review post 42 approve '已核对正文、图片和视频。' --version 3 --reviewed-attachments 201 202
```

有自有附言的转发，其贴文举报针对转发者的这条附言；纯转发的处理对象仍为原文。服务记录举报时的内容版本。处理前内容已被改过时，旧举报不能直接删除新版内容。
