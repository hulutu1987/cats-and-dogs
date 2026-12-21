<h1 align="center">
  <img src="iOS/CatsAndDogs/Assets.xcassets/sticker_cat_03.imageset/sticker_cat_03.png" width="38" align="middle" alt="猫猫比心">
  cats&amp;dogs
  <img src="iOS/CatsAndDogs/Assets.xcassets/sticker_dog_03.imageset/sticker_dog_03.png" width="38" align="middle" alt="Dog making a heart">
</h1>

<p align="center">
  <strong>对标 X 和微博的全开源公共社交平台</strong><br>
  A fully open-source social network for public conversation, inspired by X and Weibo.
</p>

<p align="center">
  <a href="iOS/">iOS · SwiftUI</a> ·
  <a href="Android/">Android · Kotlin</a> ·
  <a href="Service/">可自建服务端 · Python backend</a> ·
  <a href="LICENSE">MIT</a>
</p>

<p align="center">
  <strong>支持 AI 工具，拒绝 AI 生成内容</strong><br>
  <strong>Human creativity first. AI for assistance only.</strong>
</p>

**一起打造人类思考的新高地。** 发一条短动态，分享你拍下的瞬间。写一篇长文，讲讲什么改变了你的看法。关注作者，转发原帖，加入热门话题的讨论。AI 可以帮你润色文字、翻译贴文、转写语音评论。故事和观点来自你。

**Help us build a home for independent thought.** Share a photo in a short post or write an article about what changed your mind. Follow writers, repost their work and join conversations on trending topics. AI can help you edit, translate and transcribe. The stories and ideas are yours.

<p align="center">
  <a id="support"></a>
  用猫猫赞或狗狗赞表达喜欢 · React with a cat or a dog
</p>

> **💛 资助 · Support**  **USDT (ERC-20)**
>
> `0x00f16d042274b1022f5b714ffad1b66d4f39e0a1`
>
> **联系 · Contact** [ichat999@126.com](mailto:ichat999@126.com)

## 截图 · Screenshots

**iOS**　首页、热榜、狗狗表情 · Feed, rankings and dog stickers

<p align="center">
  <a href="docs/screenshots/ios-feed.png"><img width="32%" src="docs/screenshots/ios-feed.png" alt="iOS 图文首页和猫狗赞 · Feed with cat and dog reactions"></a>
  <a href="docs/screenshots/ios-trends.png"><img width="32%" src="docs/screenshots/ios-trends.png" alt="iOS 综合、猫系、狗系和贴文热榜 · Topic, cat, dog and post rankings"></a>
  <a href="docs/screenshots/ios-stickers.png"><img width="32%" src="docs/screenshots/ios-stickers.png" alt="iOS 评论区里的狗狗表情包 · Dog stickers in a comment thread"></a>
</p>

**Android**　多图排版、图片裁剪、翻译选项 · Photo layouts, cropping and translation

<p align="center">
  <a href="docs/screenshots/android-compose.png"><img width="32%" src="docs/screenshots/android-compose.png" alt="Android 多图编辑与网格布局 · Post editor with photo grid options"></a>
  <a href="docs/screenshots/android-crop.png"><img width="32%" src="docs/screenshots/android-crop.png" alt="Android 图片裁剪、旋转和亮度调整 · Crop, rotation and brightness controls"></a>
  <a href="docs/screenshots/android-languages.png"><img width="32%" src="docs/screenshots/android-languages.png" alt="Android 编辑器翻译语言选择 · Translation language picker"></a>
</p>

iOS 截自 iPhone 17 Pro 模拟器中的开源版，使用本地示例数据。Android 截自 Pixel 9a 真机上的早期测试版。<br>
iOS shows the open-source build with sample posts on an iPhone 17 Pro simulator. Android shows earlier test builds on a Pixel 9a.

## 主要功能 · Features

| 中文 | English |
| --- | --- |
| **原创与 AI**　请发布自己的作品。禁止发布或转发全部或部分由 AI 生成的图片和视频。 | **Original work** · Share your own work. We don’t allow posts or reposts with images or videos generated in whole or in part by AI. |
| **可选的 AI 工具**　在「我 → 设置 → AI 与语言」按需开启写作、翻译和语音转写。可预览译文、恢复原文。具体支持取决于设备、系统和语言。 | **Optional AI tools** · Choose writing, translation and transcription tools in your profile settings. Preview a translation or restore the original. Availability varies by device, OS and language. |
| **猫狗兴趣值**　两种赞都表示喜欢。阅读、发帖和互动会影响自己的猫狗倾向，只有本人可见。 | **Cat and dog affinity** · Both reactions are positive. The posts you read, write and interact with shape a private affinity score. |
| **发现与关注**　关注作者，接收新帖提醒。模糊搜索支持话题推荐，猫系、狗系、短帖和长文榜每 10 分钟更新。 | **Discovery** · Follow authors, catch new posts and find topics with fuzzy search and suggestions. Cat, dog, short-post and article rankings refresh every 10 minutes. |
| **短动态与长文**　拖动图片排序，选择 4、6、9 格或横排。长文支持封面、标题、前文和行内媒体。草稿自动保存，发布前可预览。 | **Publishing** · Drag photos into order and choose a 4, 6 or 9-tile grid or a horizontal strip. Articles support covers, titles, introductions and inline media. Drafts save automatically, and you can preview before posting. |
| **评论与分享**　发送文字、语音和猫狗表情，展开查看语音转写。转发时保留原帖卡片，公开链接可在浏览器阅读。 | **Comments and sharing** · Reply with text, voice or stickers. Expand a voice comment to read its transcript. Reposts include the original post card, and public links open in a browser. |

短动态每天最多 3 篇，长文每周最多 1 篇，未使用的额度不累积。<br>
Each account can publish up to three short posts per day and one article per week. Unused slots do not roll over.

**如何保护原创**　Python 服务检查图片和视频的[来源信息](Service/MEDIA.md)。识别到 AI 生成声明会拦截整篇贴文，不扣发布次数。来源信息可能缺失，服务也不会自动判定文字是否由 AI 撰写。公开媒体还须经过[人工审核](Service/MODERATION.md)。

**How we protect original work** · The Python service checks [media provenance](Service/MEDIA.md). If a photo or video declares AI generation, the service blocks the entire post without using a publishing slot. Provenance data can be missing. The service doesn’t classify text as AI-written. Public media also goes through [human review](Service/MODERATION.md).

## 本地运行 · Quick start

使用 Python 3.12 启动本地 SQLite 服务。macOS 的媒体处理需要 Xcode 的 Swift 编译器，其他系统需要 FFmpeg。默认调试版无需 Firebase 账号。

Run the SQLite service with Python 3.12. Media processing uses Xcode’s Swift compiler on macOS and FFmpeg on other systems. The default debug builds run without a Firebase account.

```sh
git clone https://github.com/hulutu1987/cats-and-dogs.git
cd cats-and-dogs/Service
python3.12 -m venv .local/media-runtime
.local/media-runtime/bin/python -m pip install -r requirements.txt
.local/media-runtime/bin/python server.py
```

在另一个终端运行以下命令，返回 `{"ok":true}` 后即可在模拟器内注册。<br>
Run this in another terminal. Once you see `{"ok":true}`, open a client and register a local account.

```sh
curl http://127.0.0.1:8787/v1/health
```

**[iOS 17+ · SwiftUI](iOS/README.md)** · `http://127.0.0.1:8787/v1`<br>
用 Xcode 打开 `iOS/CatsAndDogs.xcodeproj`，选择 `CatsAndDogs` 方案和 iPhone 模拟器。<br>
Open `iOS/CatsAndDogs.xcodeproj` in Xcode and run the `CatsAndDogs` scheme on an iPhone simulator.

**[Android 9+ · Kotlin](Android/README.md)** · `http://10.0.2.2:8787`<br>
用 Android Studio 打开 `Android`，选择 `debug` 和 Android 模拟器。<br>
Open `Android` in Android Studio and run the `debug` variant on an emulator.

两个模拟器默认连接同一台开发机。可用两个不同账号互发评论，验证同步。<br>
Both emulators connect to the same local service. Sign in with different accounts to try cross-platform replies.

- [服务端 · Server](Service/README.md) · [接口 · API](Service/API.md) · [Firebase 测试模板 · Firebase test setup](Service/deploy/full/README.md)
- [媒体处理 · Media](Service/MEDIA.md) · [社区审核 · Moderation](Service/MODERATION.md) · [原创素材 · Artwork](Artwork/README.md)

## 许可证 · License

项目原创代码与素材采用 [MIT 许可证](LICENSE)。[GeoNames 城市数据](Android/app/src/main/assets/nearby-cities-LICENSE.txt)、Gradle Wrapper 和 Google 翻译署名素材保留各自的[许可与使用条件](Android/README.md#第三方资源)。

Original code and artwork are available under the [MIT License](LICENSE). GeoNames data, the Gradle Wrapper and Google Translate attribution assets retain their [respective terms](Android/README.md#第三方资源).
