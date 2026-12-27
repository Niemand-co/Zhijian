# 纸间 · 单项目工作站

要选择多台电脑并查看每台的全部本地项目，请先看 [Codex 直连说明](Direct.md)。本页介绍兼容旧版的单项目连接，支持手动保存工作站画布副本。

在能访问工程的 Mac 或 Windows 上运行。纸间通过私网 HTTPS 连接这个桥接器，再由桥接器启动本机 `codex app-server --stdio`。它调用官方 Codex 协议，但无法接管 ChatGPT 桌面版已打开的窗口，也不能使用桌面版的官方远程配对码。iPad 不需要安装 Node.js 或保存主机上的 OpenAI 密钥。Windows 快速上手见 [Windows 指南](Windows.md)。

## 第一次连接

1. 安装 Node.js 22 或更新版本。若需在工作站存放任务画布，请使用含内置 SQLite 的 Node.js 22.13 或更新版本。在主机上安装 Codex 并用本人账号登录。使用 `codex --version` 验证命令可用。本项目已用 0.180.0-alpha.5.1 检查。这里使用的部分协议字段仍处在实验阶段。
2. 在 Mac 上双击项目根目录的「启动工作站.command」，在 Windows 上双击「Start-Zhijian.cmd」，选取允许 iPad 读取的具体工程。快捷启动默认只读，关闭独立计费 API。也可以进入含有 `Bridge` 的项目目录，按下方命令启动，将示例路径换成自己的工程。不要选整个用户目录。

macOS

```sh
node Bridge/server.mjs "$HOME/Projects/MyGame" --lan
```

Windows PowerShell

```powershell
node .\Bridge\server.mjs 'D:\Projects\MyGame' --lan
```

3. 仅在可信的局域网或私人 VPN 上运行。启动时选取一个私网 IPv4 地址，自动生成短期 HTTPS 证书与随机配对码。在 iPad 的「纸间」设置中点「扫描电脑配对码」（旧版叫「扫描纸间工作站码」），只扫「纸间 · 工作站配对」窗口的二维码。核对地址后点「验证并保存」。其他应用中的二维码无法用于此处配对。
4. 在纸间选择「远端 Codex 任务」并选择已有工程任务，也可明确选择「工作站对话」。普通本地对话不使用主机。任务需要在当前电脑、账号、工程路径下可见。首次使用时 iPad 可能询问本地网络或摄像头权限。
5. 按 Ctrl+C 关闭主机服务。默认重启会重新生成配对码和证书。再次配对后，可从远端任务列表重新打开工程会话。

Mac 通过 Swift 和 Core Image、Windows 通过随包附带的 [QRCode](vendor/QRCode/NOTICE) 和系统 Windows PowerShell 窗口在内存中显示二维码，无需上传或另存图片。扫码后可关闭配对窗口并保持终端运行。在原终端按回车即可再次显示，输入 `M` 再按回车可查看手动配对信息。若无法显示二维码，手动输入终端里的 HTTPS 地址、配对码、64 位证书指纹。请勿分享配对信息或截图。

Mac 若只有 ChatGPT 自带的 Node，可以把命令中的 `node` 替换为 `/Applications/ChatGPT.app/Contents/Resources/node`。Windows 支持 PATH 中的 codex.exe 和 npm 全局安装目录。Windows 生成证书需要带 `req -addext` 的 OpenSSL，程序会优先检查 Git for Windows 自带的 OpenSSL。

## 常用配置

| 设置 | 作用 |
|---|---|
| 不带 `--lan` 且不指定地址 | 仅监听 `http://127.0.0.1:8787`，供同机调试或模拟器使用 |
| `CANVAS_BIND` | 指定本机某个私网 IPv4。多网卡时选择 iPad 能到达的地址。非回环地址始终使用 HTTPS |
| `CANVAS_PORT` | 端口，默认 8787 |
| `CANVAS_CODEX` | 可执行文件或 npm 的 `codex.js` 入口的绝对路径 |
| `CANVAS_EDIT=1` | 允许 Codex 在工程工作区内编辑。需要明确确认才打开 |
| `CANVAS_TLS_CERT`、`CANVAS_TLS_KEY` | 自己管理的 PEM 证书链和私钥文件路径。务必放在工程之外并限制读取权限 |
| `CANVAS_TOKEN` | 可选固定配对码。应使用密码管理器生成的 24 到 128 个随机字母、数字、减号或下划线 |
| `OPENAI_API_KEY`、`OPENAI_MODEL` | 仅在需要独立计费的 API 模式时设置。默认模型为 `gpt-5.4-mini`，须在对应账户上可用 |

macOS 选定网卡并允许工程写入的示例

```sh
CANVAS_BIND=192.168.1.50 CANVAS_EDIT=1 node Bridge/server.mjs "$HOME/Projects/MyGame" --lan
```

## 选择对话模式

- **普通对话**走主机 Codex 的无工具临时线程。每次附带客户端选择的最近文本以及本轮图片。服务端检查 `isolatedDynamicTools`、只读沙箱、空工具集和无继承指令。若 CLI 不支持则拒绝执行。此模式需要主机在线，不会读取官方 ChatGPT 的历史。
- **工程任务**使用可恢复的 Codex 会话。列表返回当前工程和账户最近 100 个可见任务，打开时返回最近 50 轮的文字历史。已被主机报告为运行中的任务不会强行接管。独立进程之间无法保证检测到所有并发运行，请避免同时操作同一个任务。
- **API 对话**只有主机已设置密钥且 iPad 明确选择该模式才调用 [Responses API](https://developers.openai.com/api/docs/guides/streaming-responses)。请求使用 `store: false` 和流式输出。不会在 Codex 出错时自动转用 API。

## 账号来源与用量

配对后，`GET /account` 通过主机上的 Codex 查询当前登录来源。它只读取状态，不登录、切换账号或主动刷新令牌。`auth` 的值为 `chatgpt`、`apiKey`、`none` 或 `unknown`，分别代表 ChatGPT 登录、Codex 使用 API 密钥、未登录或未安装、暂时无法识别。另行配置的独立计费 API 是否可用由 `/health` 的 `api` 字段表示。

只有 ChatGPT 登录方式会查询 Codex 的用量窗口。存在数据时，`plan` 返回套餐代号，`emailHint` 只显示类似 `a•••@e•••` 的提示。`windows` 中的 `usedPercent` 是相应时段内已使用的百分比，`windowDurationMins` 是时段分钟数，`resetsAt` 是重置时刻的 Unix 秒数。部分字段可能缺省。空数组表示没有拿到用量数据。请勿据此推算剩余消息条数或 ChatGPT 客户端的可用次数。桥接器不会把完整邮箱、账号 ID、密钥、令牌或原始查询错误发送给 iPad。

## 工程任务画布

普通对话和独立白板留在 iPad。工作站只接收已配对设备为可见的 Codex 工程任务保存的画布，每个任务保留一份当前版本。每次读写都重新核对当前账号能否访问该任务、工程路径是否吻合、任务是否已持久化。刚创建的任务需先在 Codex 端保存，临时对话无法使用此接口。

无需打开 `CANVAS_EDIT`。数据库与工程目录分开，按工程的规范路径摘要命名，任务编号作为记录键。桥接器只向 Codex 请求任务元数据，画布二进制不会作为模型输入发送。以下位置请仅授权主机用户访问。

| 平台 | 主机目录 |
|---|---|
| macOS | `~/Library/Application Support/Zhijian/Boards/` |
| Windows | `%USERPROFILE%\AppData\Local\Zhijian\Boards\` |
| 其他 | `~/.local/share/Zhijian/Boards/` |

数据库随服务重启保留。更换工程路径会使用独立的数据库。请按需备份这些目录，避免将其放入工程仓库。主机上以同一用户运行且能任意读文件的进程仍可能访问数据库。

两个接口都使用与 `/health` 相同的配对认证。路径中的 `id` 是工作站返回的稳定任务编号。

- `GET /threads/:id/board` 有数据时返回 HTTP 200、`application/octet-stream` 和 `ETag`。没有保存过画布时返回 HTTP 204。
- `PUT /threads/:id/board` 接受最多 64 MiB 的 `application/octet-stream`。首次保存需传 `If-None-Match: *`，更新需把原始版本标签连同双引号原样放入 `If-Match`。成功返回 HTTP 200、`{"ok":true}` 和新的 `ETag`。
- 版本检查和写入在同一条 SQLite 语句中执行。HTTP 412 表示版本冲突，保留 iPad 上未提交的改动并先获取主机版本。不要直接重试覆盖。缺少版本条件返回 428，文件过大返回 413，任务不可访问返回 404，无法核实归属返回 503。错误正文为 `{"error":"…"}`。

## 图像回传

将工程的截图或渲染结果放在项目下 `CanvasExports` 目录的第一层。只有允许通过 iPad 查看和讨论的图片才放入此目录。工程已有的自动截图步骤可以直接将文件导出到这里。

在工程模式下发出这样的消息即可测试。

> 将 CanvasExports 下的 before.png 与 after.png 放到我的画布。请按顺序输出 [[canvas:before.png]] 和 [[canvas:after.png]]。

主机根据模型返回的标记读取指定文件并依次传给 iPad。仅接受该目录下的普通 PNG 和 JPEG，不接受符号链接、硬链接、绝对路径或子目录。最多回传 6 张，每张最多 8 MiB。iPad 向主机每轮最多发 6 张图，总计 12 MiB。该功能不会自动捕获桌面或保证 UE 仿真帧的精确时序。

## 流式回复、审批和停止

`POST /chat` 的响应是 NDJSON。每行一条事件，空行用于保活。`done` 表示数据流结束。若之前有 `error`，本轮仍算失败。

- 工程模式按顺序发送 `{"type":"thread","threadId":"…"}` 和 `{"type":"turn","turnId":"…"}`。`GET /threads/<id>` 返回的每条消息也带有 `turnId`。同一轮可能有多条用户或助手消息，同步时按轮分组并保留本地附件。
- `image` 事件的 `image` 字段是图片 Data URL。部分图片读取失败或超出张数限制时会收到 `{"type":"warning","text":"…"}`。保留该提示及已收到的内容，继续读取后续事件。
- `approval` 事件通过 `approvalId` 标识单次审批。`POST /approve` 接受 `{id, approvalId, allow}`。120 秒内未处理的审批将自动拒绝，并发出 `{"type":"approvalExpired","approvalId":"…"}`，客户端应移除对应提示。过期或重复审批返回 HTTP 409。
- `POST /stop` 使用本轮 `/chat` 请求的 `id`。最多等 5 秒。HTTP 200 的 `status` 为 `stopped` 时表示任务尚未开始就已取消，或 Codex 已确认中断。为 `completed` 时表示任务已结束。未找到请求时返回 HTTP 404，且相同 ID 的迟到请求会被拦截。超时、拒绝中断、仅断开 API 连接而无法确认远端状态时返回 HTTP 409。请在主机上核实任务及计费情况。

## 访问边界

配对码是持有者凭据。知道配对码的人可以访问这个桥接服务，包括读取本项目的可见聊天并消耗已启用的额度。不要做公网端口映射。码泄露时应马上停止服务，更新固定配对码并重新配对。

工程模式默认使用只读沙箱，拒绝额外权限请求。打开编辑后使用 Codex 的工作区写入沙箱和 `untrusted` 策略。常规沙箱内操作可能直接发生。桥接器把可识别的额外命令或文件修改审批送到 iPad，授权限单次，120 秒到期，拒绝未知、网络扩权和持续授权请求。批准沙箱外命令之前，务必看清完整命令和目标路径。没有必要时请保持只读。

列表、续接和图片回传按项目限制。Codex 进程本身沿用主机账号的文件读取、插件和工具设置，系统只读沙箱未必限制所有文件读取。需要严格隔离时，使用仅能访问该工程的独立主机账户或虚拟机。断网或点击停止时桥接器会尝试中断任务，已发生的文件修改不会自动回滚。服务进程仅在内存中对最近 500 次请求去重，重启后请先查看任务状态。

## 验证

在项目根目录运行以下命令。常规测试只使用本地测试数据，包含短暂的回环端口监听。在 Mac 上还会将三种长度的模拟配对码绘制为二维码，再用本机解码器逐字核对，不会打开配对窗口。在无法使用系统图像框架的受限环境可设置 `SKIP_MAC_QR=1` 跳过该项。

```sh
node --test Bridge/test/bridge.test.mjs
TEST_REAL_CLI=1 node --test Bridge/test/bridge.test.mjs Bridge/test/cli-integration.test.mjs Bridge/test/windows-start.test.mjs Bridge/test/windows-qr.test.mjs
```

第二条还会在单独的临时目录启动已安装的真实 Codex CLI，将其模型服务指向回环地址上的固定测试响应。测试不需要个人账户，不向真实模型发送请求。受限环境可以设置 `SKIP_LOOPBACK=1` 只运行无监听测试。

协议参考见 [Codex App Server](https://learn.chatgpt.com/docs/app-server)。桥接客户端协议位于 `iPadCanvas/Networking/Host.swift` 和本目录的 `server.mjs`。
