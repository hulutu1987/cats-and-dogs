# cats&dogs 服务端

本地开发使用 Python、SQLite 和移动端的 HTTP 客户端。默认仅监听本机回环地址。开发服务自带公开贴文阅读页，路由为 `/p/<令牌>`。保留 `deploy/full/reader/` 目录，即使不使用 Firebase 也会用到其中的静态资源。

## 在本机启动

在 `Service` 目录使用 Python 3.12。macOS 需要 Swift 编译器和系统媒体框架，其他系统需要安装 `ffmpeg` 和 `ffprobe`。

```sh
python3.12 -m venv .local/media-runtime
.local/media-runtime/bin/python -m pip install -r requirements.txt
.local/media-runtime/bin/python server.py
```

另开终端验证 `curl http://127.0.0.1:8787/v1/health`。成功时返回 `{"ok":true}`。iOS 模拟器使用 `127.0.0.1:8787`，Android 模拟器使用 `10.0.2.2:8787`。如需真机调试，可在受信网络中用 `--host` 指定开发机的局域网地址，并在两端设置相同的服务地址。

默认数据库为 `.local/development.sqlite3`。首次启动会自动建库。可从移动端注册账号，也可在本目录运行 `.local/media-runtime/bin/python seed.py` 生成两个本地样例账号和示例贴文。样例使用 Android 项目中的三张插图，随机密码只写入 `.local/demo-accounts-8787.json`。待审图片需按照[审核流程](MODERATION.md)处理后再次运行脚本。

## 本地测试

```sh
.local/media-runtime/bin/python -m unittest discover
```

测试使用临时数据库。图像、视频和音频夹具均为合成样例，保存在 `test_media/`，可用同一解释器运行 `test_media/generate.py` 重新生成。

## 自建环境

- 本机调试使用明文 HTTP。对外提供服务前需在独立环境配置 HTTPS、访问限制、运维审计和备份策略。使用 `--environment production --db /path/to/live.sqlite3` 时需要独立数据库，并配置 `CATS_DOGS_OPERATOR` 和 `CATS_DOGS_SUPPORT_EMAIL`。设置 `CATS_DOGS_PUBLIC_ORIGIN` 为自身的 HTTPS 根地址，以生成网页预览链接。
- 推送服务需要单独配置和启动。私钥、服务账号、数据库、媒体、用户资料和审核导出文件均应保存在仓库外部或 `.local/` 内。详见[接口与环境变量](API.md)、[媒体校验](MEDIA.md)和[社区审核](MODERATION.md)。
- [Firebase 邀请测试模板](deploy/full/README.md)使用独立的用户身份与数据源。两个环境之间不会自动同步账号和贴文。
