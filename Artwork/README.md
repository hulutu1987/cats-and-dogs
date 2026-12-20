# 猫狗素材

两个客户端已包含渲染结果。仅在调整素材或运行一致性检查时需要 Node.js 和 npm。在仓库根目录运行 `npm ci` 后，可使用以下命令。

| 命令 | 用途 |
| --- | --- |
| `npm test` | 检查双端表情和头像的顺序、数量、尺寸与文件内容 |
| `npm run art:avatars` | 生成猫和狗各 10 张头像，预览保存在 `build/avatars` |
| `npm run art:stickers` | 生成猫狗标志、主题图层和两组各 12 张表情 |
| `npm run art:icons` | 在装有 Xcode 和 Icon Composer 的 Mac 上生成 iOS 备用图标和预览 |
| `node Artwork/render.cjs` | 重新生成示例插画和猫狗素材 |
| `node Artwork/export-stickers.cjs build/stickers` | 导出透明背景表情 |
| `CHROME="/path/to/chrome" npm run art:preview` | 用本机 Chrome 渲染网页分享预览 |

重新生成素材时会覆盖对应资源。头像编号和表情文字会随帖子保存在数据库中，修改前请检查旧内容的兼容性。
