# iPad 本地画布

Xcode 直接复制 `iPadCanvas/BoardWeb`。已有构建产物时，编译 iPad 项目无需运行 Node。编辑网页后在本目录重新生成资源，再编译 App。

```sh
npm ci
npm test
npm run build
```

请使用 Node 22.12 或更高版本。当前开发机也可用项目本地的 `node .tools/package/bin/npm-cli.js` 代替 `npm`。依赖由 `package-lock.json` 固定。构建会运行 TypeScript 检查，然后把 React、tldraw、中文界面、字体和独立 SVG 图标打包。网页无需连接开发服务器。网络嵌入内容和外部链接仍可能需要联网。

## 开发与发布

默认构建用于本地开发和设备测试，保留 SDK 授权检查、标记与第三方声明。正式分发前，请确认 [tldraw 部署许可](https://tldraw.dev/community/license) 适用于应用用途及 WKWebView 本地来源。取得适用的[部署密钥](https://tldraw.dev/sdk-features/license-key)后，在环境中配置 `TLDRAW_LICENSE_KEY`，运行 `npm run build:production` 并重新打包。该密钥会进入前端资源，切勿在这里配置模型或服务端凭据。

## 原生接口与存储

- `src/board.tsx` 保留 SDK 工具栏、页面、图形、富文本、手绘、贴图、选择、编辑和历史。原生环境通过系统照片选择器插图，PNG 导出交给系统分享。系统粘贴事件由 tldraw 处理，[异步读取剪贴板](https://webkit.org/blog/10855/async-clipboard-api/)受 WebKit 上下文与用户操作限制。
- `src/bridge.ts` 定义 `window.board.receive` 的消息类型。画布通过 WebKit 的 `board` 通道发出 `ready` 后，等待原生发来 `load`。从此每次原生插入和定位都会请求保存。普通编辑在空闲约 400 毫秒后保存，持续操作会等到笔尖离屏。应用切换时可主动请求 `flush`。
- 文件以 tldraw 的 [document 和 session 快照](https://tldraw.dev/docs/persistence)为主体，包含页面、图元、原生素材来源、图片数据、相机和选择。附加的 `locations` 保存非原生选区及视口的引用。点击对话引用时优先定位当前对象，对象已移除时可以回到原页面上的旧位置。会话照片保存在原生侧。
- 用画笔画出足够大的闭合轮廓后，可点「问这一区域」。截图包括轮廓下的图像，矩形范围以选区边界为准。普通「提问」使用选区或当前视口。两者只向原生输入框附图，发送仍由用户决定。
- `src/pencil.ts` 接收系统双击和轻捏对应的命令。吸附与闭合事件请求原生反馈。实际触觉由设备与系统决定。原生 PencilKit 编辑器独立负责可重复编辑的手写页。

## 测试

`npm test` 验证快照去重、旧素材清理、跨页引用，以及 SDK 在 JSON 往返后的相机、选区和图片恢复。它不覆盖浏览器渲染。

`npm run smoke` 启动仅在本机回环地址监听的浏览器测试页，终端会打印地址。页面用模拟的原生接口检查图片插入与替换、文字、恢复、引用、PNG 和工具盘。按 Control-C 关闭。测试页不会打入 App。

用 Xcode 复核实际设备。建议断网重启，检查中文、工具图标、画笔、文字、照片粘贴、导出与引用跳转，再重新打开同一对话检查画面恢复。压感、防掌误触、双击、轻捏和触觉须以支持对应功能的 iPad 与 Apple Pencil 实测。
