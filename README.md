<p align="center">
  <img src="iOS/CatsAndDogs/Assets.xcassets/sticker_cat_03.imageset/sticker_cat_03.png" width="112" alt="比心的猫">
  <img src="iOS/CatsAndDogs/Assets.xcassets/sticker_dog_03.imageset/sticker_dog_03.png" width="112" alt="比心的狗">
</p>

# cats&dogs

[本地运行](#本地运行) · [开发与测试](#开发与测试) · [MIT](LICENSE) · [资助项目](#support)

一个用猫猫赞和狗狗赞表达喜欢的社区应用。阅读、创作和互动会改变自己的猫狗兴趣值。项目包含原生 iOS 与 Android 客户端、可本地运行的服务端和公开贴文阅读页。

- **发现**　关注作者，查看新帖提醒，搜索话题，浏览短动态、长文和猫狗阵营榜。
- **创作**　编辑图文、排列图片、保存草稿，发布前预览。短动态每天 3 篇，长文每周 1 篇，额度不累积。
- **互动**　文字和语音评论、猫狗表情、转发卡片与网页分享。翻译、转写和辅助写作取决于设备与系统支持。

## 本地运行

用 Python 3.12 启动服务。macOS 需要 Xcode 的 Swift 编译器，其他系统的媒体处理依赖 FFmpeg。

```sh
git clone https://github.com/hulutu1987/cats-and-dogs.git
cd cats-and-dogs/Service
python3.12 -m venv .local/media-runtime
.local/media-runtime/bin/python -m pip install -r requirements.txt
.local/media-runtime/bin/python server.py
```

在另一终端运行 `curl http://127.0.0.1:8787/v1/health`。返回 `{"ok":true}` 后可在模拟器中注册本地账号。两个模拟器默认连接同一台开发机，建议用两个账号互发评论。

| 客户端 | 打开方式 | 默认服务地址 |
| --- | --- | --- |
| [iOS 17+](iOS/README.md) | Xcode 打开 `iOS/CatsAndDogs.xcodeproj`，选择 `CatsAndDogs` 方案与 iPhone 模拟器 | `http://127.0.0.1:8787/v1` |
| [Android 9+](Android/README.md) | Android Studio 打开 `Android`，选择 `debug` 和 Android 模拟器 | `http://10.0.2.2:8787` |

[本地服务](Service/README.md)使用 SQLite。运行默认版无需 Firebase 账号。[Firebase 模板](Service/deploy/full/README.md)需要自建项目和访问规则。签名、部署密钥与用户数据请留在版本库外。

## 开发与测试

- [iOS 测试与真机配置](iOS/README.md) · [Android 构建与测试](Android/README.md)
- [服务端接口](Service/API.md) · [媒体处理](Service/MEDIA.md) · [社区审核](Service/MODERATION.md)
- [原创图标、头像和表情素材](Artwork/README.md)

## 许可证

项目原创代码与素材采用 [MIT 许可证](LICENSE)。

[GeoNames 城市数据](Android/app/src/main/assets/nearby-cities-LICENSE.txt)、Gradle Wrapper 和 Google 翻译署名素材各自保留原有许可或使用条件，详见 [Android 资源说明](Android/README.md#第三方资源)。

## Support

欢迎自愿资助 cats&dogs 的开发和维护。以下为项目的 **ERC-20** 公开收款地址。

```text
0x00f16d042274b1022f5b714ffad1b66d4f39e0a1
```

转账前请与维护者确认具体代币及网络。
