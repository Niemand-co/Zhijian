# 纸间 Zhijian

简体中文 · [English](README.en.md)

纸间把 AI 对话和无限画布放在 iPad 的同一屏。用 Apple Pencil 圈出草图的一部分提问，之后点按对话里的引用，就能回到画布上的原处。

对话和画布默认保存在 iPad 上。你也可以连接自己的 Mac 或 Windows 电脑，继续处理 Codex 任务。当前版本尚不支持在 iPad 上独立登录 ChatGPT。

## 给 AI 编程助手的构建说明

在 macOS 上安装 Xcode 和 iOS 模拟器运行时。项目使用 Xcode 27.3 验证，目标系统为 iPadOS 26 及以上。仓库已包含画布资源，编译模拟器版本无需 Node.js、签名或账号。

在仓库根目录运行以下命令，编译应用和 UI 测试，再运行画布存储测试。

```sh
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
xcodebuild -project iPadCanvas.xcodeproj -scheme iPadCanvas \
  -destination 'generic/platform=iOS Simulator' \
  -derivedDataPath .build/Simulator CODE_SIGNING_ALLOWED=NO build-for-testing
bash Scripts/BoardTests/run.sh
```

- **原生界面**　修改 `iPadCanvas/` 下的 Swift 代码。在 Xcode 中选择 iPad 模拟器，按 ⌘R 运行应用，按 ⌘U 运行测试。
- **真机签名**　在本机 `Config/Local.xcconfig` 设置 `DEVELOPMENT_TEAM` 和 `ZHIJIAN_BUNDLE_PREFIX`。Git 已忽略此文件。
- **画布**　修改 [WebBoard/src](WebBoard/src) 后，用 Node.js 22.12+ 和 npm 运行下方命令，重新生成 `iPadCanvas/BoardWeb/`，再编译应用。

```sh
(cd WebBoard && npm ci && npm test && npm run build)
```

原创代码采用 [MIT 许可证](LICENSE)。[tldraw SDK](iPadCanvas/BoardWeb/tldraw-LICENSE.txt) 和[其他依赖](iPadCanvas/BoardWeb/Notices.txt)保留各自的许可。
