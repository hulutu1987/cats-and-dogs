# cats&dogs for iOS

SwiftUI 客户端支持 iOS 17 及以上版本。应用使用 Apple 系统框架，无第三方 Swift 软件包。可直接用 Xcode 打开 `CatsAndDogs.xcodeproj`。修改 `project.yml` 后，在本目录运行 `xcodegen generate` 更新工程。

## 本地运行

默认推荐完整客户端，不需要 Firebase 或开发团队。按[服务端说明](../Service/README.md)启动本地服务，在 Xcode 中选择 `CatsAndDogs` 方案、Debug 配置及 iPhone 模拟器。默认 API 地址为 `http://127.0.0.1:8787/v1`。如使用其他端口，在 Xcode 的 Run 环境变量中设置 `CATS_DOGS_API_URL`。请用临时测试账号运行。

真机调试需要自己的开发团队、应用标识和手机可达的服务。局域网调试可使用本机 Bonjour 主机名。用 `python3 Tools/package_full_device.py --help` 查看真机打包参数。该脚本的局域网模式使用 19866 端口，需同步设置服务端端口。仅在指定 `--device` 时安装。

## 测试

以下命令在本目录运行。模拟器型号可以换成已安装的型号。

```sh
xcodebuild test -project CatsAndDogs.xcodeproj -scheme CatsAndDogs \
  -destination 'platform=iOS Simulator,name=iPhone 17 Pro' \
  -only-testing:CatsAndDogsTests
python3 -m unittest discover -s Tools -p 'test_*.py'
```

界面测试会创建账号和测试内容。请单独启动 `python3 Tools/review_test_server.py`，并在 Test 环境中设置 `CATS_DOGS_TEST_URL=http://127.0.0.1:18887/v1` 及 `CATS_DOGS_REVIEWED_FIXTURES=1`。这个服务使用临时数据库，仅监听本机，依赖与常规服务一致。

## 可选配置

- [Firebase 完整版](../Service/deploy/full/README.md)使用示例项目名 `catsdogs-example`。接入自己的服务时，同步修改客户端和服务端的项目名和区域地址。设置 `PUBLIC_CONFIG` 为本地 `Service/deploy/full/client.json` 的绝对路径，打包脚本会从同一目录读取 `live.js`。客户端配置仅需 `projectId` 和 `apiKey`，请勿放入私钥或服务账号。
- `catsdogs-OnlineTesting` 是独立的文字测试方案，使用 `catsdogs-text-example` 与本地 `Service/deploy/firebase/client.json`。
- 发布前替换 `com.example.catsdogs`、设置自己的签名团队、推送能力和 HTTPS 服务地址 `CATS_DOGS_API_URL`。另行配置 `CATS_DOGS_PRIVACY_URL` 和 `CATS_DOGS_SUPPORT_URL` 或由服务提供对应页面。请按实际部署核对隐私清单及社区条款。
