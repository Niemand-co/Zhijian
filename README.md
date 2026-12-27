# 纸间 Zhijian

纸间是一款面向 iPad 的个人项目，把 AI 对话、Apple Pencil 手写和可编辑的无限画布放在同一屏。你可以圈选草图提问，点历史消息回到原来的位置，也可以连接自己的电脑继续 Codex 任务。

当前为 0.4.0 开发版。独立 ChatGPT 登录仍在验证[授权与回调](Docs/OAuth/README.md)，公网连接默认关闭，尚未完成真实跨网测试。详情见[远端连接说明](Docs/Codex-remote-access.md)。

打开 [iPadCanvas.xcodeproj](iPadCanvas.xcodeproj)，选择 iPadCanvas 方案和一台 iPad。当前使用 Xcode 27.3 构建，最低系统版本是 iPadOS 26。白板运行资源已经放在工程内，Xcode 构建无需启动网页服务器或另装 Node。

## 在 iPad 上试用

- 单栏聊天时，从左半边向右滑打开历史，从右半边向左滑打开画布。以手指落点为准，途中越过中线不会触发另一项操作。向下滑收起软件键盘并保留草稿。
- 历史展开后，在侧栏或灰色遮罩上左滑只收起历史。也可以点遮罩收起。画布展开后，在聊天区或画布标题栏向右滑只收起画布，再从聊天左半边右滑才打开历史。全屏时可在画布标题栏右滑。绘图区、分隔条和 Apple Pencil 保留原有操作。
- 麦克风用于听写，点勾转成可编辑草稿，点叉取消。输入框为空时点波形进入语音聊天，开始后可暂停、打断朗读、继续说话。系统语音识别优先在本机进行，部分设备或语言会由 Apple 处理音频。纸间不保存原始录音。语音聊天按轮次收音并朗读文字回复，工程任务和独立计费 API 每轮确认后才发送。此功能与 ChatGPT 官方语音模式分开。
- 首页点「打开画布」。用底部的画笔、文字、形状、箭头等工具编辑，拖动对话与画布中间的分隔条改变宽度。双击分隔条复位。右上角箭头切换全屏。
- 用照片按钮、拖放或「…」菜单里的文件及粘贴功能加图。画闭合圈后点「问这一区域」，或选中图形后点「提问」。无选区时引用当前视口。图片会先出现在输入框，点发送才交给所选模型。点对话中已发送的画布引用可回到原处。
- 「手写草图」打开原生 PencilKit。可以在白板「…」里批注当前画面，保存后以图片放回白板，原笔迹单独保存。在「继续编辑手写页」中再次修改。默认遵循系统绘图设置，亦可允许手指绘制。
- 每个对话单独存储文字、草稿、引用、画布快照和手写页。数据保存在本机应用容器，卸载应用可能丢失。「移除记录」只从对话列表移除，保留素材文件。重要画面可用「…」导出。当前没有多端同步。
- 键盘可用 Command-N 新建对话、Command-Shift-B 切换画布、Command-Return 发送或停止。

## 日常对话

新建对话优先在本机使用 Apple 设备端文字模型。系统需支持 Apple 智能且已下载语言模型。没有本机模型时，白板、手写、输入与草稿仍可使用。当前版本未接入 iPad 独立登录 ChatGPT 或使用其套餐。登录授权不会开放官方私人聊天历史。详见[个人项目接入研究](Docs/ChatGPT-iPad-access.md)。

## 远端 Codex 与多台电脑

[App Server 登录、远控和画布验证记录](Docs/Codex-App-Server.md)说明了账号与设备配对的区别，并提供本机可复测的画布工具示例。该示例尚未接入 iPad 界面。

**只安装了 Windows 桌面客户端**时，可使用[纸间本地插件](DesktopPlugin/README.md)。在开发机上使用 Go 1.26 和 Node.js 运行 `bash DesktopPlugin/package.sh`，从 `Builds/` 选择匹配 Windows 处理器的 x64 或 ARM64 压缩包。解压后运行 `Install-Zhijian.exe`，重启 Codex，在本地对话中选择插件并输入「打开纸间连接面板」。在电脑上点击「开启连接」，然后用纸间扫码。运行插件的 Windows 电脑无需另装 CLI、Node 或 OpenSSL。

进入「远端 Codex → 添加电脑 → 扫描电脑配对码」。每台电脑各配对一次，点选电脑即可搜索它的本地项目、查看任务、继续会话或新建任务。列表支持下拉刷新和移除电脑。项目来自各自的 Codex App Server，范围取决于本机账号和工作区。一次可以在纸间发起一轮回复。单机多目录项目可为新任务指定工作目录。

以下是 Mac 或选择手动运行启动器时的步骤。已使用上述 Windows 插件时无需重复运行启动器。

1. 在可信私网内的每台电脑上准备近期 Codex CLI、Node.js 22.13 以上版本与 OpenSSL，运行 `codex login status` 确认已登录。
2. 从源码运行时，Windows 打开 `Start-Codex-Direct.cmd`，Mac 打开 `启动 Codex 直连.command`。阅读提示，确认地址与权限后输入 `YES`。扫描本次启动生成的二维码，核对指纹，点「验证并保存」。请勿分享二维码。持码者可以使用该用户的完整 App Server。
3. 保持电脑和终端在线。Ctrl+C 可结束连接。重启后重新扫码，确认仍是原电脑和账号，才选择保留任务与画布关联。请勿分享二维码。持码者可以使用该用户的完整 App Server。

纸间使用[官方 Codex App Server](https://learn.chatgpt.com/docs/app-server)的实验性 WebSocket 接口。启动器在本机提供 TLS 和临时配对凭据，不解析任务内容。纸间仅请求只读任务，电脑端的 Codex 账号负责用量。画布保留在 iPad，主动发送的引用图随问题传给电脑。查看[连接说明及排错](Bridge/Direct.md)。

## 兼容模式 · 单项目工作站

在 Windows 上使用 [Start-Zhijian.cmd](Start-Zhijian.cmd) 与同目录的 Bridge，按 [Windows 快速上手](Bridge/Windows.md) 连接自己的 Codex。工作站仅供选择了远端的会话使用。

在 Mac 上安装并登录 Codex，确保电脑和 iPad 位于同一可信网络。双击 [启动工作站.command](启动工作站.command)，选择一个可以让 iPad 访问的具体项目目录。保持终端打开，在「纸间」设置中扫描「纸间 · 工作站配对」窗口的二维码，核对地址和证书指纹，再点「验证并保存」。请勿分享二维码或配对码。按 Control-C 停止服务，下次启动要重新配对。ChatGPT 桌面端的远程授权码需在官方应用内完成，参见[官方远程连接说明](https://learn.chatgpt.com/docs/remote-connections)。

该快捷方式默认对工程只读，关闭独立计费的 API。「工作站对话」通过电脑的 Codex 临时会话生成，「远端 Codex」可以继续当前项目的任务。设置可查看主机登录来源和主机返回的额度。需要 Windows 主机、图片回传、独立计费 API 或项目写入时，见[主机说明](Bridge/README.md)。

打开已有远端 Codex 任务，在右侧画布「…」选择「保存画布到工作站」。每次保存上传一份当前可编辑画布、手写原稿和任务关联图片，最大 64 MiB。不会随备份上传对话正文或未发草稿。放进画布的文字和图片随画布保存。仅在主动操作时传输，已连工作站也不会自动备份日常对话。在另一台设备打开该任务后，点「载入工作站画布副本」，应用会创建新对话保留原件。版本不一致时拒绝覆盖。Mac 的副本保存在用户目录 `Library/Application Support/Zhijian/Boards`，请保护该目录。

## 编译、归档与安装

默认配置适合模拟器。要在真机上使用自己的签名，请在 `Config/Local.xcconfig` 填写以下两项，替换示例值。此文件由 Git 忽略，App 和 UI 测试会共用配置。

```xcconfig
DEVELOPMENT_TEAM = YOUR_TEAM_ID
ZHIJIAN_BUNDLE_PREFIX = com.example.Zhijian
```

工程自动为 App 加上 `.iPad` 后缀，为 UI 测试加上 `.iPad.uitests`。保持前缀稳定，便于持续访问原应用的数据和已配对电脑。首次安装需启用 iPad 开发者模式并信任开发者。

在项目根目录执行以下命令。第一条只在本地归档并导出开发 IPA。第二条还会把该 IPA 解包、核验签名和白板资源，然后安装到指定 iPad，启动并检查进程。两条选择一条执行即可。

```sh
Scripts/package.sh
Scripts/package.sh "你的 iPad 名称"
```

输出位于 `Builds/iPadCanvas-0.4.0-dev.ipa`。归档保存在脚本打印的 `.build/package.*/iPadCanvas.xcarchive`。仅限描述文件覆盖的设备，不能直接用于公开分发。主机扫码配对和 Apple 开发者签名是两件独立的事。执行 `bash Scripts/package-direct.sh` 可单独生成 Mac 和 Windows 直连包。

## 本地验证

在 Xcode 选择 iPad 模拟器，按 Command-U。UI 测试使用隔离的本地会话，覆盖历史与设置、绘图与引用、收起和重新打开画布、PencilKit 手写及取消流程。测试使用模拟触摸。压感、倾斜、悬停、双击、轻捏、触觉及防掌误触需配合支持它们的 Apple Pencil 和 iPad 实测。

要运行双机界面测试，先在单独终端执行 `node Scripts/DeviceUITests/fixture.mjs`，再按 Command-U，结束后按 Ctrl+C 停止测试服务。没有该服务时双机界面用例会跳过。该服务只在本机回环地址运行。

以下命令在 Mac 上运行白板存储、主机协议、临时 Codex CLI 和 Swift 网络测试。网络测试使用回环地址上的模拟数据，不向真实模型发消息。白板依赖和构建方式见 [WebBoard/README.md](WebBoard/README.md)。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
(cd WebBoard && npm test)
TEST_REAL_CLI=1 node --test Bridge/test/*.test.mjs
bash Scripts/DirectTests/run.sh
mkdir -p .build/check
xcrun swiftc iPadCanvas/Networking/{Host,DirectCodex,RelayPipe}.swift Bridge/test/SwiftClient.swift -o .build/check/swift-client
node Bridge/test/swift-client.mjs
bash Scripts/VoiceTests/run.sh
bash Scripts/BoardTests/run.sh
```

## 当前边界

这是独立开发版。当前的语音功能使用系统听写和朗读，尚未接入 ChatGPT 实时语音或 Codex 云任务。画布使用本地 tldraw SDK 开发构建，保留其许可标记，公开分发前需落实许可。PencilKit 手写页和 tldraw 图元分别存储，尚无 Photoshop 式图层、实时多人同步或模型直接改图能力。

[最初方案](iPad-Canvas-Plan-v0.1.md) 包含尚未实现的远期目标。

## 许可证

纸间的原创代码采用 [MIT 许可证](LICENSE)。第三方依赖、字体、图标和随附资源各自保留原许可。

- 画布使用 [tldraw SDK 5.7.0](iPadCanvas/BoardWeb/tldraw-LICENSE.txt)。本仓库附带开发版本，生产部署请按 [tldraw 许可说明](https://tldraw.dev/community/license) 单独取得适用授权。
- 前端依赖见[画布第三方声明](iPadCanvas/BoardWeb/Notices.txt)和[打包声明](iPadCanvas/BoardWeb/board.js.LEGAL.txt)。
- 桌面组件依赖见 [QRCode](Bridge/vendor/QRCode/LICENSE)、[go-qrcode](DesktopPlugin/host/third_party/go-qrcode/LICENSE) 和 [WebSocket](DesktopPlugin/host/third_party/websocket/LICENSE.txt)。
