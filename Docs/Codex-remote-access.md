# 纸间能否复用 Codex 官方跨网连接

核对时间为 2026 年 12 月 27 日。纸间的 Windows 插件能复用桌面版内置的 Codex 程序。公开资料暂未给出让自建 iPad 客户端作为受控端的配对对象、经 OpenAI 托管的远程连接读取项目和操作会话的注册办法。未找到公开接口并不能证明将来不会开放，也不能推断合作伙伴的权限范围。

## 官方配对流程

Windows 桌面端允许远程访问后，在 iPad 的官方 ChatGPT 里使用同一账号和工作区，扫描官方码，按提示完成本人验证。配对成功的主机会出现在官方客户端的 Codex 或 Remote 列表中。纸间可以把识别出的官方通用链接交给 ChatGPT 打开，配对后的会话和设备权限留在官方客户端。[远程连接指南](https://learn.chatgpt.com/docs/remote-connections) · [Codex 移动端](https://learn.chatgpt.com/docs/mobile)

在本机随附的 Codex 0.180.0-alpha.5.1 中，只读核对了命令帮助以及 App Server 导出的请求类型。没有开启官方远控、生成真实配对码或访问用户的远程设备。

| 官方能力 | 可做的事 |
| --- | --- |
| `remoteControl/enable`、`disable`、`status/read` | 管理电脑端的远程连接状态 |
| `remoteControl/pairing/start`、`codex remote-control pair` | 在主机端生成短期配对码 |
| `remoteControl/pairing/status` | 查询该配对码是否已被认领，响应字段为 `claimed` |
| `remoteControl/client/list`、`client/revoke` | 查看或撤销已配对的客户端 |
| `codex app-server --listen` | 给自建客户端提供独立协议连接，外部 WebSocket 需要认证和 TLS |

[官方命令参考](https://learn.chatgpt.com/docs/cli/reference#codex-remote-control)明确区分受管理的远程客户端和自建协议客户端。[App Server 指南](https://learn.chatgpt.com/docs/app-server)介绍了后者的接入。公开资料没有说明普通 ChatGPT 登录或套餐 OAuth 会让第三方应用获得远程设备权限。

## 向 OpenAI 确认第三方接入资格

下面的问题可通过 [OpenAI 支持](https://help.openai.com/) 咨询。请不要附带二维码、登录凭据或对话内容。此稿未发送。

> I am building a personal iPadOS client called Zhijian. Can a third-party native app register as a managed Codex Remote Control client, claim the official desktop QR or manual pairing code with the user's explicit consent, and use OpenAI's hosted relay to list the user's paired computers, projects and threads? Is there a documented SDK, enrollment process, or partner access program for this capability? Is this authorization separate from Sign in with ChatGPT and plan usage? I am asking about the supported client-side integration, not generating pairing codes on the host.
