# cats&dogs mobile development API

Default http://127.0.0.1:8787, Android emulator http://10.0.2.2:8787. All listed paths start with /v1. JSON objects, UTF-8. IDs and cursors are opaque strings, createdAt is Unix seconds (integer). Missing nullable fields are JSON null. Send Authorization: Bearer <token> on every authenticated call, including image GET. Error status 4xx/5xx with {"error":"machine_code","message":"中文说明"}; clear session on 401, discard inaccessible content on 403/404. Pages use {"items":[],"nextCursor":null|string} and accept ?cursor= and ?limit= (default 20, max 50).

- POST /auth/register {email,password,name,avatar?,termsVersion,privacyVersion} → {token,user,recoveryCode}. Submit both version strings as `2026-12-17.3` after explicit user acceptance. Production requires both current versions. Local development fixtures may omit both fields, in which case no receipt is recorded. Only the development service accepts older installed clients sending both fields as `2026-12-17` or both as `2026-11-30`. It records each pair unchanged. Existing receipts are never upgraded on login. Production registration with a missing or outdated version returns 400 before creating the account. Display the one-time recoveryCode for offline safekeeping. POST /auth/login {email,password} → {token,user}. Either may include deviceClass:"phone" (default) or "tablet". Latest login replaces the previous session for that device class. POST /auth/reset {email,recoveryCode,password} → {recoveryCode} (rotated). POST /auth/logout {} → {}.
- GET /me → User. PATCH /me {name?,avatar?,bio?,city?,website?} → User. DELETE /me {password} → {}. The authenticated user includes email and petAffinity. Public profiles contain id, name, optional avatar, bio, city, website, publication, score, revision and the four relationship fields below.
- GET /me/name-availability?name=… → {available:boolean}. This signed-in check excludes the current account. Registration and profile edits both recheck uniqueness inside the write transaction and return 409/nickname_taken if another writer claimed that name.
- GET /posts (optional ?mine=1 for owned posts, cursor/limit supported) → page of Post. GET /posts/{id} → Post. POST /posts {requestId,text?,visibility:"public"|"private",imageBase64?:<JPEG or PNG raw base64>,videoBase64?:<MP4 or MOV raw base64>} → Post. This legacy single-media format supports standard posts of up to 3000 characters and images of up to 4 MiB. The editor section below covers long posts, ordered mixed media, versioned edits and publishing limits. POST /posts/{id}/repost {requestId} → Post. PATCH /posts/{id} {visibility} → Post. DELETE /posts/{id} → {}. Post = {id,authorId,authorName,text,imagePath:null|"/v1/media/...",visibility,createdAt,likes,dislikes,myReaction,commentCount,originalId:null|string}. Reposts show original body/image and originalId. For original author and jump-to-original, fetch originalId.
- PUT /posts/{id}/reaction {value:-1|0|1} → Post. GET /posts/{id}/comments → page (oldest first). POST /posts/{id}/comments {requestId,text?,audioBase64?:string,parentId?:string|null} → Comment. GET /posts/{id}/comments/{cid} → Comment for deep link. DELETE /posts/{id}/comments/{cid} → {}. Comment = {id,postId,authorId,authorName,text,parentId:null|string,createdAt,likes,dislikes,myReaction}. PUT /posts/{id}/comments/{cid}/reaction {value:-1|0|1} → Comment.
- For posts and comments alike, +1 (`likes`, notification kind `like`) means 猫猫赞 and -1 (`dislikes`, notification kind `dislike`) means 狗狗赞. Both are equally positive. Each user has one active choice per target, including existing records. Send 0 to clear it. Repeating a value leaves the timestamp and notifications unchanged. Switching replaces the choice and its notification. The server supplies a positive `message` for both notification kinds.
- A successful PUT to either reaction endpoint augments the returned Post or Comment with two integer fields, `reactionBaseRevision` immediately before the change and `reactionRevision` immediately after, inside the same write transaction. The values are equal for an unchanged reaction. Switching may advance the revision by more than one. Patch the matching cached item and advance to the returned revision only when the cache belongs to the same session and matches the base. On a mismatch or missing fields, revalidate the feed normally. The fields are absent from ordinary reads.
- GET /notifications → page. Item {id,postId,commentId:null|string,actorName,kind:"comment"|"reply"|"like"|"dislike"|"repost"|"report",createdAt,read}. GET detail/comment again before rendering. POST /notifications/{id}/read {} → {}. Report outcomes also have nullable postId and optional message, and may link to unavailable content.
- POST /reports {postId,commentId?:string|null,reason} → {id}. POST /blocks {userId} → {}. GET /blocks → {items:[{id,name}]}. DELETE /blocks/{id} → {}. A block severs both directions of a follow and removes the accounts from each other’s feeds. Removing a block does not restore those follows.
- GET /health → {ok:true}. The feed requires authentication. Incidents and account requests can be recorded via POST /me/support {text} → {id}; authenticated owner reads GET /me/support → {items:[{id,text,status,reply,createdAt}]}.

### 前台内容同步

`GET /revision` 立即返回 `{revision:integer, trendAccess:string}`。认证、内容版本和热榜可见性标记在同一个数据库快照中读取。`/posts` 响应也包括这两个字段。进入前台时先核验会话和缓存权限，媒体仍须经认证读取，响应禁止缓存。

`GET /revision?since=142&wait=8` 用于前台长轮询。两个参数必须同时提供且不可重复。since 是上次已应用的非负 64 位有符号整数版本号，wait 是 0 至 8 的整数秒。版本不同立即返回，相同则等待变更或到期后返回相同格式的心跳。版本可能跨多个数值，也可能在撤回或替换状态后变化。以是否相等作判断。

- 每个活跃登录会话保持一个在途监听。收到变更后按当前权限重新读取可见内容，再用已应用的版本继续监听。收到相同版本的心跳直接续接。切换账号或离开前台时取消监听。401 结束该会话。
- 服务端按数据库隔离唤醒，事务提交后通知等待者。后台管理工具在其他进程提交的变更也会被检查，检查间隔最多 0.5 秒。等待期间不持有数据库事务。单库最多 32 个等待请求，每会话最多 4 个，超限返回 503 和 `sync_busy`，客户端可临时改用无参数查询并稍后重试。
- 热榜的普通互动仍按整十分钟采样。账号屏蔽、删帖或其他可见性变化由 trendAccess 提前触发复核，长轮询不会使每次点赞都重建热榜。

在 `Service` 目录用服务的 Python 环境执行 `python3 -m unittest -v test_live_revision`。7 项测试通过本机回环地址和临时数据库发起真实 HTTP 请求，覆盖关注与取消、发帖、评论、转发、猫狗赞、心跳、断线释放、退出登录、账号停用、并发上限、参数校验和读写竞态。社交写入测试将兜底检查间隔调到 8 秒，要求写请求完成后 1 秒内，已挂起的请求能读到已提交的版本。该断言不包含手机网络和界面渲染时间。热榜测试通过模拟时钟验证下一次刷新仍间隔 600 秒。

### 账号、推送与搜索

昵称去掉首尾空白、折叠连续空白并忽略大小写查重。昵称限 1 至 40 个字符，不允许控制字符和 `. # $ [ ] /`。旧账号的昵称保持原样。资料可逐项更新，未提交的字段保持不变。简介上限 300 字，所在城市可选且不超过 60 字，个人网站可选且仅接受 200 字以内的 HTTPS 网址。传入空字符串可清除选填信息。城市只用于公开资料，独立于发帖时选择的城市。

注册或修改资料时可提交 `avatar`，也可单独提交 `PATCH /me` 修改头像。默认造型使用 `cat_01` 至 `cat_10` 或 `dog_01` 至 `dog_10`。自定义头像在本机裁剪后以 `jpeg:` 加不换行的标准 Base64 提交。服务仅接受 256 × 256、无隐私元数据、解码后不超过 49,152 字节的 JPEG。上传失败时整次资料更新回滚。省略字段会保留原头像，空字符串会清除头像，选择头像不影响猫狗倾向。

已登录且有权查看时，用户资料和关注列表返回 `avatar`，贴文、评论和首页更新返回 `authorAvatar`，转发另带 `originalAuthorAvatar`，互动通知返回 `actorAvatar`。未设置时省略这些字段。黑名单、站外分享和系统推送均不含头像。举报主页时只记录当时头像的摘要，复核移除仅清空仍与举报时一致的头像。

Local service accepts names up to 40 characters, bios up to 300, passwords 8–128, comments up to 1000. Password recovery rotates the recovery code and invalidates all sessions. Logout invalidates this session. Deleting a synthetic account cascades through its credentials, sessions, posts, media, comments, votes, notifications, blocks and support case records.

PUT /me/push {platform:"apns"|"fcm",token:string} → {}, DELETE /me/push → {}. The registration belongs to this exact signed-in session. GET /notifications/{id} → notification with the same checks as the inbox. After receiving an opaque notificationId from the OS, authenticate, fetch that notice, then fetch the target in the current account. For a report outcome the postId is null and message contains the result.

The optional local push worker runs with python3 push_worker.py [--once] and uses the same --db path as the API. It stages eligible sessions at event creation and verifies session, current access and unread status immediately before dispatch. Jobs contain only platform, device token and notification identifier. Retries back off and reclaim expired leases. The transport can receive a duplicate after a lost provider acknowledgement. Reusing the notice identifier allows the client/provider to coalesce repeated alerts. Credentials and inbound account data stay outside source control.

`GET /posts?q=…` 在当前账号可读的帖子中匹配正文、长文标题与前文、转发附言，以及发布者和原作者昵称。搜索词最长 120 个字符。忽略大小写、全半角和井号，用空白分词。各词都需命中，次序不限，可以分布在不同字段。单个词在同一字段内匹配，忽略文本中的空白。除连续子串外，两字起可按顺序总共跳过至多两个字，四字起也允许一处增删或替换。单独输入井号返回空结果，`%` 和 `_` 不作通配符。比如“山海 春风”能搜到标题含“山与海”、正文含“春风”的帖子。

支持同时传 `mine=1`、`topic`、`limit` 和 `cursor`。话题筛选仍精确匹配，服务先核验可见性并匹配搜索词，再按帖子 ID 倒序分页。图文列表优先读取 `thumbnailPath`，缺失时使用 `imagePath`，在详情中按需读取原图。缩略图读取同样验证帖子与原帖权限。


## 关注与转发

登录结果、本人及访客主页都含 `followingCount`、`followerCount`、`isFollowing`、`followsMe`。仅本人可以读取 `GET /me/following` 和 `GET /me/followers`。分页参数为 cursor 和 limit（默认及最大 100），可选 q 匹配规范化昵称或用户编号。结果为 `{items:[{id,name,avatar?,bio,isFollowing,followsMe}],nextCursor,revision}`。ID 游标防止不同页重名。两端聚合同版分页后按拼音或拉丁字母 A–Z 分组，其他名称归入 #，可本地搜索昵称、拼音、首字母和编号。

`PUT /users/{id}/follow` 传入可读原帖或评论的 `{postId}`、有效分享链接的 `{profileToken}` 或在已有单向关系时传 `{}`。`DELETE /users/{id}/follow` 无需请求体。两者均返回四个关系字段及 revision。已存在任一方向关注时，`GET /users/{id}` 和对应 /posts 不要求 postId，`POST /reports` 可只传 userId 和 reason。屏蔽会永久解除双向关系，停用账号不计入列表，注销会级联清理关系。

转发响应中的 `authorId/authorName/createdAt/commentary` 属于转发者。`originalId/originalAuthorId/originalAuthorName/originalCreatedAt/text/attachments` 引用根原帖。封面使用第一项附件的缩略图，纯文字时用正文摘要。点卡片打开原帖。再次转发不会递归嵌套卡片。每次读取重新检查可见性，不复制原图或视频。



## 公开贴文链接

用户主动分享时，已登录客户端调用 `POST /v1/posts/{id}/share-link`，请求体包含当前版本号，例如 `{"version":1}`。接口响应为 `{"url":"/p/<令牌>"}`。版本冲突时返回 409，应重新加载原帖，让用户确认后再分享。将返回值与服务的公开 HTTPS 根地址组合。

浏览器访问 `/p/<令牌>` 阅读公开贴文，`/p/<令牌>.json` 返回对应内容。这两个地址不带 `/v1` 前缀。持有该链接的人无需登录。失效、被删除或不再公开的贴文不能继续通过原链接读取。独立的 Firebase 模板使用分享快照，撤回方式见[邀请测试模板](deploy/full/README.md)。

## 本机运行与处置

公开媒体新增 `moderationStatus` 字段（`pending` 或 `published`），已有字段和认证接口继续使用。注册可提交 `termsVersion`、`privacyVersion` 记录对应版本和时间，旧客户端缺少这两项时保留空白同意历史。公开主页也可从有效帖子或分享链接提交举报。值班命令、封禁、申诉及注销行为见[内容审核运行手册](MODERATION.md)。

在此目录执行 `python3 server.py`。服务默认绑定本机 127.0.0.1:8787。使用 `python3 server.py --db /absolute/path/dev.sqlite3 --port 8788` 可建立另外一套持久化测试数据。开发数据库及样例登录资料存放在忽略版本控制的 .local 目录。执行 `python3 -m unittest -v` 会创建独立临时库并进行 HTTP 集成测试。开发首页样例运行 `python3 seed.py` 后按列出的编号审核原创素材，再原样重跑以生成示例互动。

举报只向本机值班工具开放。运行 `python3 moderate.py reports` 查看举报编号和状态，运行 `python3 moderate.py report 1` 阅读举报内容。对于带图原帖，`python3 moderate.py report 1 --image /absolute/private/path/review.jpg` 可将原附件写入一个新的私有文件。核实后以 `python3 moderate.py resolve 1 remove '实际处置理由'` 移除对应帖子或评论，或将 remove 改为 dismiss 结案。记录保留举报时间、处置时间和理由，举报人的互动通知中会显示结果。账号支持工单用 `python3 moderate.py tickets` 查看，用 `python3 moderate.py reply 1 '具体答复'` 回应。

本地测试使用恢复码重设密码。用户成功恢复后必须保存新恢复码。此环境不发送验证邮件。内容过滤包含文字检查、图片/视频/语音公开前人工审核与发布后举报复核。对外运营的值班人、支持联系方式、响应时限、生产身份服务仍由服务负责人配置。

正式环境使用 `python3 server.py --environment production --db /absolute/path/live.sqlite3`，需先设置 `CATS_DOGS_OPERATOR` 和 `CATS_DOGS_SUPPORT_EMAIL`。不会将已有的开发或沙盒账号自动转入正式环境。已有数据库保留历史归档。

### 可选系统推送

移动应用内的互动通知使用同一数据库。开启外部投递时单独启动 `python3 push_worker.py`，需要 Node.js 20 或更新版本。开发服务启动时不会启动该进程。

- APNs 使用 `CATS_DOGS_APNS_ENV`（sandbox 或 production）、`CATS_DOGS_APNS_TEAM`、`CATS_DOGS_APNS_KEY_ID`、`CATS_DOGS_APNS_TOPIC`（对应签名包的 Bundle ID）和 `CATS_DOGS_APNS_KEY_FILE`（受控目录的 .p8 路径）。标准 alert 载荷只含通用标题、提示与 notificationId。协议见 [Apple 推送请求](https://developer.apple.com/documentation/usernotifications/sending-notification-requests-to-apns)。
- FCM 使用 `CATS_DOGS_FCM_ACCOUNT_FILE` 指向同一测试项目的消息发送服务账号凭证。Android 普通 Debug 包仅含应用内通知。生成 FCM 构建时设置 Gradle 属性 `catsdogsFcm=true`、`catsdogsFirebaseAppId`、`catsdogsFirebaseProjectId`、`catsdogsFirebaseSenderId` 和 `catsdogsFirebaseApiKey`。这些 Android 客户端配置与服务端凭证分开。用户开启系统通知后才请求消息令牌。设备收到编号后使用自己的登录会话读通知。参见 [Android 消息接收](https://firebase.google.com/docs/cloud-messaging/android/receive)。
- APNs 的私钥和 FCM 的服务账号文件留在服务运行环境。命令行工具按投递结果重试或注销失效设备。凭证缺失时返回待重试。应用内通知继续可读。开发验收使用本地模拟投递结果。

## 个人中心的公开发帖资料

GET /me、登录结果 user 和 GET /users/{id}?postId={context} 均返回 publication 和 score。publication 包含 postCount、originalCount、repostCount 和 lastPublishedAt（秒或 null）。score 包含 value（无有效样本时为 null）、maximum、sampleCount 和 description。综合分统计含当天在内最近 30 个 UTC 自然日的有效公开互动。阅读他人帖子或收到有效阅读各 1 分，给贴文点猫猫赞或狗狗赞均得 1 分，收到任一种贴文赞均得 2 分，参与或收到评论各 2 分。每日最多 10 分，30 日总分最多 100。无有效样本返回 null。阅读与评论按人、帖、UTC 日期去重，每人对每帖仅计当前有效赞。切换赞的类型会更新事件日期，取消则移除该样本。评论上的赞不增加综合分或话题热度。删帖、改为私密、删除评论、屏蔽和账号删除都会影响结果。公开页显示聚合分数和样本数。

GET /users/{id}/posts?postId={context} 返回可访问的公开发帖分页，按发布时间倒序；GET /me/posts 查看自己的同类公开列表。两者接受 limit、cursor。帖子使用原有 Post 结构，转发帖的 originalId 指向原帖。即使查看者恰好是私密原帖的作者，公开页面也不会展示该原帖的转发。完整本人帖子仍通过 /posts?mine=1 管理。有任一方向的关注关系时可省略 postId。其他用户需要可访问帖子的作者或评论者入口，也可使用下方的个人主页分享链接。每次分页均重新校验访问权限。

个人资料和作者帖子分页均返回 revision，由同一次数据库读取取得，使客户端可以避免混合不同权限版本的统计和帖子。


PUT /posts/{id}/view {} 在首页停留阅读或查看详情后记录有效阅读。服务器确定账号和 UTC 日期，同一读者同一帖每日记一次，自阅和非公开来源不计。重复上报不产生通知或信息流 revision 变化。公开 Post.viewCount 为当前权限下近 30 个 UTC 日期的有效浏览次数；私密内容为 null。浏览读者仅在隔离数据库内保存，没有读者名单或浏览历史查询接口。服务启动和运行中跨 UTC 日期时清理超过窗口的原始浏览记录。评分查询使用账号、帖子及日期索引，浏览不会触发信息流重读。资料页在进入和刷新时取新分数。

只有本人资料包含 `profileLink`（默认 `null`）。`POST /me/profile-link {}` 开启共享并返回 `{token}`，重复调用会返回同一令牌。两个客户端均使用 `catsdogs://profile/{token}` 分享主页。调用 `DELETE /me/profile-link` 后链接失效，重新开启共享会生成新令牌。已登录者可用 GET /profiles/{token}、GET /profiles/{token}/posts 访问公开资料和公开帖子分页，未发帖的用户也可主动共享其公开资料。相互屏蔽、链接失效或账号删除均返回不可用。使用公开链接查看自己也只返回公开字段，邮箱、关注列表与浏览历史均不会展示。


## 仅本人可见的猫狗倾向

注册和登录返回的 user、GET /me 及 PATCH /me 的响应中包含只读的 `petAffinity`，例如 `{"cat":67,"dog":33,"samples":3,"camp":"cat"}`。旧版服务可缺省此字段。通过作者入口或分享链接查看资料始终不含此字段，包括查看自己的公开页。客户端无法写入阵营、比例或样本数。该结果按请求计算，不持久化、不调用 AI，也不影响评分和热榜。

含今天在内最近 30 个 UTC 自然日内，每次符合条件的主动行为记 1 个样本。仅统计本人可见、公开且已通过审核的作品及完整可见的评论链。私密、待审、撤回、屏蔽、停用等情况下的不可见内容不计。只阅读也可形成倾向。

| 倾向 | 行为 | 去重规则 |
| --- | --- | --- |
| 猫猫 | 有效阅读他人贴文 | 同一原帖及其转发合计每天 1 次 |
| 猫猫 | 发表原创 | 每篇 1 次，修改不重计 |
| 狗狗 | 转发他人作品 | 同一原帖在窗口内共 1 次 |
| 狗狗 | 在他人贴文下评论或回复 | 同一原帖及其转发合计每天 1 次 |
| 猫猫或狗狗 | 对他人贴文或评论送出对应的赞 | 每个目标仅计当前的赞，按最后一次实际选择的时间归入窗口 |

本人对自己的贴文及他人转发的本人原作进行的阅读、评论和贴文赞不计。评论赞按被赞评论的作者判断，在自己帖子下给别人的评论点赞也可计入。旧库升级为评论赞增加 `changed_at`，仅从同一评论、同一账号和同一类型的通知中回填时间。无法确认日期的旧赞继续展示，不推测日期或补计近期样本。

`samples` 为总样本数。猫猫百分比 `cat` 四舍五入至整数，狗狗百分比 `dog` 为 100 减去 `cat`，零样本时各为 50。少于 3 个样本时 `camp` 为 `exploring`。其余根据显示的猫猫百分比判断，45 至 55 为 `balanced`，高于 55 为 `cat`，低于 45 为 `dog`。

## 热门话题、视频与语音

`GET /trends` 返回近七天可见的公开话题。`items`、`cats`、`dogs` 各自最多 30 项，每项包含 topic、postCount、score、catLikes、dogLikes。先识别井号标签，无标签时取正文开头，重复标签按规范化话题去重。`GET /posts?topic=…` 返回对应的可见帖子，按 ID 分页。

`searchSuggestions` 为当前登录账号从 `items` 中选出的最多 8 个推荐话题。每项沿用综合榜的字段和真实热度。默认提示可以取首项，点击建议后用 `topic` 精确定位。旧服务缺少该字段时客户端可用 `items` 前几项。缓存推荐时须按账号、可见性和热榜窗口隔离。

推荐与热榜共用十分钟采样和权限验证。每个话题按本人在不同帖子上的信号累计，同一帖子只计最高一项。猫猫赞或狗狗赞 5 分、评论 4 分、发帖或转发 3 分、阅读或关注本帖发布者 2 分。用户对本人帖子和本人作品转发的阅读、评论或赞不额外加分。未参与或同分时沿用综合榜顺序。服务不返回个人权重，五个公开榜单的名次与热度不受推荐排序影响。

`shortPosts` 和 `longPosts` 分别提供近七日公开短动态和长文榜，包含无话题作品。每榜最多 30 篇，排除转发，按热度、发布时间、原帖 ID 降序排列。作者基准 2 分，每名其他用户仅取最高行为分，猫猫或狗狗赞 6 分、评论 3 分、浏览 1 分。双方屏蔽、审核和可见性过滤与话题榜一致。条目包含 `postId`、`authorName`、`title`、`score`、`catLikes`、`dogLikes`。短动态取正文首行前 32 个字符，无正文时显示媒体类型。长文使用填写的标题和 `coverPath`，历史长文无封面时该字段可缺省。点条目可按 `postId` 读取原帖。

- 综合榜按每个话题的独立账号计分。同一账号只取最强一项，贴文猫赞或狗赞 6 分、有效评论 3 分、原创或转发 2 分、有效阅读 1 分。自己给自己的作品互动不额外加分。
- 猫系榜和狗系榜按相应赞的独立账号数计分。设 C 和 D 为两类人数，猫系热度为 `6C + floor(4C² / (C+D))`，狗系对称，零支持不入该榜。同一人可在不同帖子为两类各贡献一次。展示的猫狗赞数为过滤后的实际票数。按热度、综合分、最近发布时间降序，再按规范化话题名排序。榜单不返回用户个人阵营。
- 服务器在每个 UTC 整十分钟周期的首次查询时生成快照。updatedAt 为采样时间，nextRefreshAt 为下个边界，serverTime 为服务时钟，单位均为 Unix 秒。客户端依据两者的差值调度。GET /revision、GET /posts 和 GET /trends 同时提供 trendAccess 字符串，权限或内容失效时要提前复查。普通互动在下一周期计入。缓存由单服务进程持有，重启后首次读取重新采样。

兼容的单附件请求允许上传一张 JPEG/PNG 或一个最大 24 MiB、最多 60 秒的 H.264/HEVC MP4/MOV 视频。多附件使用下节的 `attachments` 数组。视频长边最多 4096 像素，总面积最多 4096 × 2160。仅上传媒体时可省略 text。系统从可解码画面生成封面，转发按原帖权限引用已净化文件。

识别到 AI 生成图片或视频时，返回 HTTP 422 和 `{"error":"ai_media_prohibited","message":"…","attachmentIndex":1}`。可定位时提供从 0 开始的附件下标。下标对应本次提交顺序，旧版单附件为 0，转发不带下标。此响应表示没有创建或修改作品、没有使用发布次数。保留草稿，作者移除或更换相关附件后，使用新请求编号重新发布。纯可见性修改可收回为私密，但不能将含受限附件的帖子重新公开。公开和私密发帖执行相同规则。详见[来源检查](MEDIA.md)。

历史附件有可空的 `aiSource` 和 `aiLabel`。原始文件带有指定的 IPTC/XMP 生成来源记录时 aiSource 为 `iptc`。嵌入的 C2PA 凭据校验成功且其活动清单记录生成来源时为 `c2pa`。较旧的文件声明只保存了判定结果，返回 `recorded`。三种来源均返回兼容字段 `aiLabel: "ai_generated"`，可显示“文件声明含 AI 生成内容”。其他附件这两个字段均为 null。帖子级字段对应首个携带来源声明的附件。来源标识表示文件内曾有相应记录。旧版视觉模型给出的 `likely_ai` 保留在历史数据库中，但不会作为公开来源声明提供给任何客户端。

`POST /posts/{id}/comments` 支持语音评论。传 `audioBase64`，可省略 `text`、提供手工附文或用户确认的系统转写。仅语音的评论返回 `text: ""`、`audioPath` 和 `audioDuration`。支持 60 秒、4 MiB 以内的 AAC/M4A、单声道或双声道 PCM/WAV。发布的原音与附文继续适用审核、屏蔽、可见性和删除规则。所有媒体读取都需要会话。视频和语音支持单个 HTTP 字节区间。

移动端使用设备支持的 Apple 或 Google 能力翻译或转写。旧版 `POST /translations` 和 `POST /voice/transcribe` 对有效会话返回 HTTP 410 和 `{"error":"device_processing_required","message":"请更新应用，使用设备的翻译或听写功能。"}`。服务在读取请求体前结束请求，既不解析录音也不读取贴文正文。该响应与请求中所指内容是否存在无关。

媒体校验、来源读取、元数据净化及开发环境的安装步骤见[媒体服务](MEDIA.md)。旧库在打开监听端口前迁移，无法安全净化的原件会阻止启动，可在离线副本中核查对应记录。服务不会改写历史备份。

## 贴文编辑

作者的编辑列表使用 `GET /posts?mine=1`，按 `nextCursor` 继续读取，可包含私密和待审作品。每次编辑带上原帖 `version`。其他账号不能编辑原作者的内容，转发者可单独修改自己的附言。新旧客户端走同一套服务端计数。

| 接口 | 用途 |
| --- | --- |
| POST /posts/quote | 按账号和贴文类型查询当前可发布次数。正文与媒体不参与此请求。 |
| POST /posts | 新建作品。使用新的 requestId；网络中断后携同一请求体和 requestId 重试。 |
| PATCH /posts/{id} | 编辑自己的作品。携带 version、requestId、正文、可见范围、布局及需要的附件。每次成功编辑递增版本。单独的旧版 visibility 操作仍支持。 |
| POST /posts/{id}/repost | 新建转发。可附 text（自己的附言），计入当天短动态次数。 |

查询次数时提交 `{"kind":"standard"}` 或 `{"kind":"long"}`。编辑时另传 `postId` 和 `version`。响应包含 `kind`、`period`（day 或 week）、`limit`、`remaining`、`resetAt`（UTC Unix 秒）和 `allowed`。短动态和转发每天共 3 次，长篇每周 1 次。两类互不占用，分别在 UTC 零点和每周一 UTC 零点重置，未使用次数不累计。公开、私密和待审作品均计数。删帖或审核移除不退还次数。修改已有内容不占用次数，不能更改已发布的篇幅类型。

发布事务再次校验次数。超限返回 429/`quota_exhausted`，发帖失败不占用次数。编辑冲突返回 409/`post_conflict`，其他设备已保存的版本会保留。相同 requestId、路径和内容的重试可读取已提交的结果，变更请求内容时请生成新编号。

发布新帖和转发时可以提交顶层字符串 `deviceModel` 和 `locationCity`。手机型号取自发布设备，城市取自发帖者在本次发布中确认的系统定位结果。每个字段允许 1 至 80 个 Unicode 标量，缺少信息时省略字段。空白、控制字符、换行、额外的经纬度与地址字段会被拒绝。服务把来源随帖子保存并执行相同的可见性检查。在动态列表、详情、作者资料和搜索中，响应仅包含该帖实际保存的字段。编辑请求应省略来源字段。转发记录本次转发设备的来源，旧帖和旧客户端保持可用。

标准正文最多 3000 个 Unicode 码点，长文上限 20000。正文中的有限 Markdown 格式与用户输入一同保存。附件由两个原生端按统一的布局规则渲染。下面是一份使用两个已存在附件重新排序的编辑请求。

```json
{
  "requestId": "an-edition-unique-to-this-attempt",
  "version": 2,
  "kind": "standard",
  "visibility": "public",
  "text": "**海岸**\n\n> 午后的潮声",
  "layout": "grid",
  "placement": "after",
  "attachments": [{"id": "202"}, {"id": "201"}]
}
```

短动态的 `layout` 可以使用 `grid4`、`grid6`、`grid9` 和 `horizontal`。旧 `grid` 和 `stack` 保留兼容。`placement` 支持 `before` 和 `after`。附件列表顺序决定呈现顺序，网格容量不改变实际附件数量。每篇最多 9 件，可混合图片和短视频，新文件形如 `{"kind":"image","dataBase64":"…"}` 或 kind 为 video；单张最多 4 MiB，视频最长 60 秒，一帖附件合计最多 24 MiB。编辑时省略 attachments 会保留已存附件，空数组会清空，已有 id 仅限当前原帖。同一列表不接受重复的已有编号。上传检测和隐私清理在写事务前完成；最终事务再次核对身份、版本、剩余次数及需保留的引用。任何失败均整体回滚。

长文须有正文、单行标题 `articleTitle`（1 至 80 字）、前文 `articleLead`（1 至 240 字），首个附件必须为封面图片。其余 0 至 8 件图片或视频按 `mediaParagraphs` 插入正文。该数组与不含封面的附件逐一对应，数字 0 表示正文前，1 表示第一段后，以此类推。去除正文两端空白后按换行符分段，同一段的媒体沿用附件顺序。只有封面时可提交空数组。服务端将长文布局统一为 `stack` 与 `after`。长文示例省略了实际的 Base64 数据。

```json
{
  "requestId": "coast-story-01",
  "kind": "long",
  "visibility": "public",
  "articleTitle": "海岸的一天",
  "articleLead": "日出前，渔船已经离港。",
  "text": "码头上还亮着灯。\n海风渐渐变暖。",
  "attachments": [{"kind":"image","dataBase64":"…"},{"kind":"video","dataBase64":"…"}],
  "mediaParagraphs": [1]
}
```

Firebase 邀请测试库有独立限制，只接受逐件预审的附件，每件最多 512 KiB。参考[邀请测试模板](deploy/full/README.md)。

Post 响应新增 `kind`、`version`、`layout`、`placement`、`attachments` 和转发者自己的 `commentary`。转发的 `text`、附件和布局取自可见原文，编辑转发时使用 kind=standard，将自己的附言放在 text 中；可清空附言。新媒体返回 id、kind、path、thumbnailPath、duration、aiLabel 和宽高；视频宽高取缩略图，旧资源尺寸可为空。历史单附件以 id=legacy 表示，可直接保留到新编辑。旧客户端的 imagePath、videoPath 和 thumbnailPath 指向首个可见附件。多图和转发仍按当前读者重新鉴权，撤回、替换附件、屏蔽或重新待审后，旧链接会立即按当前权限失效。具体审核操作见[审核手册](MODERATION.md)。
