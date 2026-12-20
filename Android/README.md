# cats&dogs Android

使用 Android Studio 打开本目录。需要 JDK 17 或兼容版本、Android SDK 36，最低支持 Android 9（API 28）。请保留同一仓库中的 [Service](../Service/) 目录，部分单元测试会读取其中的图片样例和同步脚本。

## 在模拟器运行

先按[服务说明](../Service/API.md)启动本地服务，再在本目录执行以下命令。Windows 使用 `gradlew.bat`。

```sh
./gradlew :app:assembleDebug
./gradlew :app:testDebugUnitTest :app:testReleaseUnitTest :app:testProductionOrigin
```

在 Android Studio 选择 `debug` 变体和模拟器运行。默认地址为 `http://10.0.2.2:8787`，指向开发机的本地服务。构建的安装包位于 `app/build/outputs/apk/debug/app-debug.apk`。

使用 USB 真机时，可通过 `adb reverse tcp:8787 tcp:8787` 转发到开发机，再运行 `./gradlew :app:installDebug -PcatsdogsDevEndpoint=http://127.0.0.1:8787`。自定义地址只填服务源地址，客户端会追加 API 路径。

## 可选构建

- `release` 使用 `-PcatsdogsReleaseEndpoint=https://你的服务域名` 指定正式服务。发布前需自行配置包名和签名。
- `googleFull` 使用 Firebase 实时数据库和 [live.js](../Service/deploy/full/live.js)。请将仓库中的 `catsdogs-example` 替换为自有项目 ID，核对实际数据库及网页域名，在 `Service/deploy/full/client.json` 中填入项目的 `projectId` 和客户端 `apiKey`。可执行 `./gradlew :app:assembleGoogleFull :app:testGoogleFullUnitTest`。
- `onlineTest` 是可选的 Firestore 文字版，使用 `catsdogs-text-example` 占位符及 `Service/deploy/firebase/client.json`。默认调试版不需要 Firebase。
- 推送默认关闭。自建服务可按 [push.gradle](app/push.gradle) 的属性配置 FCM。请将本机配置保留在版本库外。

## 第三方资源

- 城市数据由 GeoNames 提供，改编内容及 CC BY 4.0 声明见[数据说明](app/src/main/assets/nearby-cities-LICENSE.txt)。
- 绘制翻译署名的 `google_translate_attribution.png` 属于 Google 品牌资源，供 Google 翻译结果标注使用。
- Gradle Wrapper 由 Gradle 提供，遵循 Apache 2.0。脚本及 JAR 内保留许可，版本和校验值可对照 [Gradle 发布校验表](https://gradle.org/release-checksums/)。
