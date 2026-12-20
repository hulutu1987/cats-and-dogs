# Firebase 邀请测试模板

移动端在构建时打包 `live.js`，运行时使用 Firebase Authentication 和 Realtime Database。每位获邀用户都能读取房间的事件记录。此配置用于受信成员之间的测试，勿存放真实个人资料或敏感媒体。单机开发可直接运行 [Python 服务](../../README.md)。

## 使用自己的项目

1. 在独立的测试项目启用邮箱密码登录，创建 Realtime Database，初始权限保持拒绝访问。确认项目 ID、数据库实例名和地区对应的域名。
2. 在本目录、`iOS`、`Android` 的源码和构建脚本中查找并替换占位符 `catsdogs-example`。同时核对数据库 URL、Hosting 域名、`firebase.json` 中的实例名与页面内容安全策略，以及两个客户端对这些地址的校验。当前模板约定默认实例使用 `<项目 ID>-default-rtdb.firebaseio.com`。
3. 在此目录创建本地文件 `client.json`，内容为 `{"projectId":"替换为自己的项目 ID","apiKey":"替换为自己的客户端 API Key"}`。应用只使用公开客户端配置。服务账号和管理凭据不能进入安装包。
4. 使用测试账号的 Authentication UID 生成邀请规则。在本目录执行以下命令，确认生成的文件只允许计划邀请的成员访问。该文件包含邀请名单，已加入忽略列表。

```sh
umask 077
python3 rules.py "uid=${TEST_UID:?set TEST_UID}" > database.rules.json
```

5. 先在本地模拟器完成测试，再使用自己的项目部署数据库规则和可选的 Hosting 资源。两端需要使用相同版本的 `live.js`。代码库不包含已部署项目、成员名单或预审媒体。

## 媒体与公开分享

邀请库只接受逐件预审的附件，每件最大 512 KiB。`review_samples.py` 可离线生成待审候选数据，由管理员人工核对内容和元数据后再处理。生成的文件应保存在私有目录。

用户主动分享后，`/p/<令牌>` 对应的公开副本可由持有链接的人匿名阅读。编辑原帖不会同步修改已生成的副本。撤回时需从数据库单独移除相应的 `live/shared/<令牌>` 记录。外部保存的副本可能仍然存在。

## 离线测试

在本目录运行。浏览器测试需要 `playwright-core`，所有页面请求都由本地样例响应。将 `CHROME` 设为本机 Chrome 可执行文件的路径。

```sh
node test_live.js
node test_home.js
node test_share.js
node test_reader.js
python3 -m unittest test_rules test_rollout test_public_flow
```

运行完整规则测试前启动本机 Realtime Database Emulator，设置 `FIREBASE_DATABASE_EMULATOR_HOST=127.0.0.1:9000`，端口与本地模拟器一致。未设置时会跳过需要模拟器的测试。

另有仅供文字客户端使用的 [Firestore 规则](../firebase/firestore.rules)。该模板使用 `catsdogs-text-example` 占位符，配置放在 `../firebase/client.json`。规则允许已登录成员读取公开文字内容，请将它与完整测试库隔离。
