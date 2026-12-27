# 纸间能把哪些工作交给 Codex App Server

**建议用 App Server 承载已经连接的 Codex 会话和画布交互。** 把「登录 Codex」「连接一台电脑」「允许读取或修改画布」作为三个独立状态。纸间不能用其中一个状态推断其他两个。离开电脑后，iPad 仍需自己的模型访问方式。

## 登录的是哪台设备

| 使用场景 | 谁负责登录和续期 | 对纸间的影响 |
| --- | --- | --- |
| 用户在自己的 Windows 或 Mac 上使用已登录的 Codex | 该主机上的 Codex | 纸间连接授权主机后可显示这一台的登录来源、套餐与可用限额。按 ChatGPT 登录时，调用受该账号和工作区的 Codex 权益限制。使用 API Key 时单独计费。 |
| App Server 管理登录 | 运行该实例的一端 | 可通过浏览器或设备码完成授权。即使在 iPad 的浏览器确认，获得登录状态的仍是发起请求的实例。该流程不会把远程电脑上的账号变成 iPad 的独立登录。 |
| 纸间接入 Sign in with ChatGPT 并使用套餐 | 纸间负责自己的 OAuth 授权和刷新 | 取得套餐授权后可直接请求模型。若另有 App Server 运行时，也可让它处理推理和工具调用，无须再让用户登录一次。 |

来源见 [Codex 账号与计费](https://learn.chatgpt.com/docs/auth#openai-authentication)、[App Server 认证](https://learn.chatgpt.com/docs/app-server#auth-endpoints)和[第三方套餐与 App Server 的接法](https://developers.openai.com/siwc/token-sharing-open-source/codex-app-server)。

**新应用的资格仍需确认。** 官方明确允许已用 App Server 内置认证的本地或开源应用继续使用，建议迁移到 Sign in with ChatGPT，并明确不允许商业或托管服务使用这一内置认证。文档未明确承诺新开发的原生 iPad 应用可以直接沿用。正式移动端登录适用标准 OAuth 应用审核。个人自用的动态注册是否适用 iPad，见[已有调研](ChatGPT-iPad-access.md)和[移动端说明](https://developers.openai.com/siwc/native-mobile)。

**iPad 运行时是另一项依赖。** 官方介绍过用 Swift 编写客户端，本地部署通常还需一个为目标系统构建的 App Server 子进程。本机 Codex 可执行程序的平台标记为 macOS，本机 iPhoneOS 27.3 SDK 编译 Swift 的 `Process()` 不通过。未找到可直接链接的官方 iPadOS 运行库。即使自行完成 Rust 移植，应用接入资格和远控配对也需要单独解决。[官方架构介绍](https://openai.com/zh-Hans-CN/index/unlocking-the-codex-harness/) · [官方 SDK](https://learn.chatgpt.com/docs/codex-sdk)

## 为什么账号登录后没有官方电脑列表

官方要求相同账号和工作区，每台控制设备与每台主机分别建立信任。把同一账号登录到新设备上仍需完成配对。官方 App 在配对后使用受管中继。公开的自定义客户端流程需要先有可达且通过认证的 App Server 地址。[远端连接指南](https://learn.chatgpt.com/docs/remote-connections) · [命令参考](https://learn.chatgpt.com/docs/cli/reference#codex-remote-control)

在 Mac 随附的 `codex-cli 0.180.0-alpha.5.1` 中，`ClientRequest.json` 默认列出 111 个方法，包含实验项时共 197 个。逐项核对后得到以下结果。

| 接口 | 实际作用 |
| --- | --- |
| `account/login/start` | 以 `chatgpt` 请求浏览器授权，以 `chatgptDeviceCode` 请求设备登录。两种方式都用于登录此 Codex 实例。 |
| `remoteControl/enable`、`disable`、`status/read` | 操作主机的远程受控状态。 |
| `remoteControl/pairing/start`、`pairing/status` | 主机生成配对码、检查是否已被认领。状态响应只有 `claimed`。 |
| `remoteControl/client/list`、`client/revoke` | 要先指定主机的 `environmentId`，列出或撤销控制它的设备。 |
| `environment/add` | 调用者须已知执行环境标识和 `execServerUrl`，无法据此发现账号下的所有主机。 |
| `project/list`、`thread/list` | 连接目标实例后获取项目和会话。该版本的项目接口仍属实验功能。 |

七个 `remoteControl/` 方法只出现在实验清单。公开文档和该版清单均未提供第三方客户端认领官方码、发现受控主机并接入官方中继的一整套接口。对合作伙伴是否另有开放渠道，参见[给官方的咨询稿](Codex-remote-access.md)。纸间目前的直连机制按电脑单独授权。官方仍把 WebSocket 传输标为实验性，不应将原始服务端口直接暴露在公网。[传输说明](https://learn.chatgpt.com/docs/app-server)

## 在 Mac 上做了什么验证

在工程根目录运行 `node Scripts/CodexProbe/check.mjs`。本次使用 Node 24 与上述 Codex 版本。只在本机回环地址临时监听。[验证脚本](../Scripts/CodexProbe/check.mjs)为 Codex 创建全新的临时目录，结束时清理。若运行环境禁止监听回环地址，则无法执行本机 OAuth 回调和模拟模型测试。

1. **真实登录入口**　使用工程的 [AppServer 客户端](../Bridge/codex.mjs) 初始化空实例，确认未登录。请求 ChatGPT 登录，校验返回的 HTTPS 授权链接和本机回调，立即取消，再次确认未登录。未打开链接、请求设备码、交换令牌或消费额度。
2. **真实项目接口**　空实例的 `project/list` 和 `thread/list` 均返回空列表。只检查了远控协议定义，未启用远控或配对设备。
3. **真实工具往返，模拟推理**　在只读临时会话注册 `board` 工具。脚本模拟模型的三段响应，真实 App Server 依次向客户端发出两次 `item/tool/call`，拿到虚构选区内容与修改建议的待预览状态，最后完成一轮文字回复。校验了调用顺序、提案内容和最终消息。未接触真实画布、模型、iPad 或远端主机。

此版本尝试同时开启 `isolatedDynamicTools` 和命名空间工具时返回只接受独立函数的错误。通过测试的是普通临时会话的命名空间工具。公开套餐预览对工具分组还有要求，所以需要在取得授权后另测真实模型。不能从这里推断所有内置工具都已禁用。[实验性动态工具](https://learn.chatgpt.com/docs/app-server#dynamic-tool-calls-experimental) · [套餐限制](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)

## 建议的第一版画布体验

用户用 Apple Pencil 圈选，点「问这一区域」，在输入框确认要发的内容。纸间固定本次授权的选区、对象标识与版本。Codex 可以读取这一份选区，返回一张可编辑便签的建议。用户继续书写时，提案先显示为预览，并保留「应用」「放弃」。应用前重新核对画布和对象版本，有冲突就让用户重新确认。一次应用对应一次撤销。

当前 [画布桥接](../WebBoard/src/bridge.ts) 可以导出选区图片，[iPad 直连客户端](../iPadCanvas/Networking/DirectCodex.swift) 可以发送图片，但尚未实现上述动态工具和提案预览。正式接入时应把读写权限绑定到当前主机、会话、轮次与选区，拒绝未知工具。让客户端校验和创建对象，避免执行模型返回的任意脚本。白板原件和撤销记录继续留在 iPad。
