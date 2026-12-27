# 纸间如何在 iPad 上独立使用 ChatGPT 套餐

准备对外提供安装包时，可直接查看[原生移动端注册、HTTPS 回调和外部测试清单](OAuth/README.md)及网站文件模板。

## 结论

个人有官方途径。OpenAI 的开发教程明确列出在本地运行的个人项目、开源项目，以及获选的私有应用。纸间自用时可以研究个人项目这条路。没有依据要求为此先成立公司、购买企业套餐，或先公开代码。个人项目资格与原生 iOS 的审核规则要分别判断。[OpenAI 开发教程](https://developers.openai.com/cookbook/articles/sign-in-with-chatgpt)

OpenAI 支持团队在一个个人原生 Android 项目的答复中确认，个人本地项目的代码仓库可以保留为私有，同时提醒开发者移动端有标准审核。这个答复对 iPad 有参考价值，未确认纸间能否免审。[官方支持答复](https://community.openai.com/t/eligibility-of-chatgpt-go-for-a-private-personal-android-application/1448018)

登录身份、使用套餐、获取私人历史是三个不同的问题。前两项可以通过相应的授权获得，第三项没有随登录或套餐授权开放。纸间需要自己维护对话上下文和画布文件。[套餐接入概览](https://developers.openai.com/siwc/token-sharing-open-source) [请求状态与限制](https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations)

| 事项 | 本机个人项目或开源工具 | 标准原生 iPad 客户端 |
| --- | --- | --- |
| 注册 | 首次由用户在系统浏览器授权，服务端动态签发应用标识 | 在具备权限的 OpenAI Platform 组织中注册公开客户端，提交审核 |
| 前置条件 | 工具符合用途要求，所选账号、工作区和地区允许使用套餐 | 组织有 OAuth apps 权限，能提供已注册 HTTPS 回调和关联域名，另外确认套餐权限 |
| 典型回调 | 本机 127.0.0.1 上的临时 HTTP 端口 | 系统认证会话和已注册的 HTTPS 通用链接，或开发者网站回调 |
| 审核依据 | 公开的动态注册步骤没有列出预先提交商业合作申请的步骤 | 官方原生移动端指南明确写明适用标准 OAuth 应用审核 |
| 私人聊天历史 | 不开放 | 不随该授权开放 |

动态注册的操作见[首次注册和登录](https://developers.openai.com/siwc/token-sharing-open-source/sign-in)。原生接入要求见[iOS 与 Android 指南](https://developers.openai.com/siwc/native-mobile)和[注册与审核说明](https://developers.openai.com/siwc/request-client-id)。两套流程在个人原生移动应用这一交叉场景上的优先级没有公开说明，不能据此承诺免审。商业[合作意向表](https://openai.com/form/sign-in-with-chatgpt-interest/)另列了开源开发者文档入口。

## 按个人项目验证

1. 使用纸间自己的应用名。每台 iPad 持久保存一个随机安装标识。启动仅监听回环地址的临时回调服务。按官方动态注册规范生成一次性的 state、nonce 和 PKCE 参数，使用系统浏览器。不要读取或复制 ChatGPT App 或 Codex 的登录凭据。
2. 首次以 `dynamic_agent_client` 进入注册。用户自行选择账号、工作区并明确同意使用套餐。回调成功后使用本次签发的客户端标识换取授权，复用时仍使用该注册对应的标识。回调失败或用户取消要停止。
3. 按官方规范校验身份、签名、颁发者、受众、时效、nonce 和实际授予的权限。必须有 `chatgpt.tokens.use.direct` 才可按套餐发模型请求。只获得身份时明确显示未开启套餐。令牌仅保存在设备钥匙串，按账号、工作区和注册隔离，支持注销、续期和撤销。[账号管理](https://developers.openai.com/siwc/token-sharing-open-source/profiles-and-sessions) [失败处理](https://developers.openai.com/siwc/token-sharing-open-source/errors-and-recovery)
4. 取当前账号允许的模型列表，用户选定模型后从 iPad 直接调用公开的 Responses API。HTTP 模式设置 `store: false` 和 `stream: true`，每次附所需历史和用户选择的附件。返回额度不足或不允许时停止，禁止自动切换到单独计费的 API。初次启用时说明计费来源，提供[管理用量](https://chatgpt.com/settings/usage)入口。[模型调用](https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference) [界面要求](https://developers.openai.com/siwc/ui-ux-guidelines)
5. 套餐通道当前不能直接提交音视频去转写。可以继续用系统语音识别和朗读，在获得用户确认后将转写的文字发给模型。允许使用套餐的范围和存储要求以[接入条款](https://openai.com/policies/sign-in-with-chatgpt-terms/)为准。

此方案中的“本机”描述应用运行地点。使用 OpenAI 模型仍要联网。即便纸间只在 iPad 保存历史，生成回复所需的文字和图片仍需交给所选服务。按照[接入条款第 3.1 节](https://openai.com/policies/sign-in-with-chatgpt-terms/)，纸间必须允许免费使用这项套餐接入，每个人只能使用自己的授权及额度。

## 本机回调实验

2026 年 12 月 27 日在独立的第十代 iPad 模拟器上验证了系统浏览器回调。iPadOS 27.3 的系统认证会话访问模拟器自身的临时本地端口，收到 302 跳转后，应用监听器在 `/auth/callback` 验证一次性测试值并停止。整个过程只访问本机地址，无需另一台主机提供回调服务。详情见[隔离实验和复现说明](../Scripts/CallbackProbe/README.md)。

本次未请求 OpenAI 授权。实验只验证了浏览器到应用的回环通信，不能证明真实登录、套餐资格、真机行为或移动端审核豁免。纸间开发版中没有集成测试监听器。

## 需要正式注册时

进入 [Platform 的 OAuth apps](https://platform.openai.com/oauth-apps) 检查可用性。标准合作伙伴通道目前有限开放，入口缺失可能表示组织未开通该功能，创建应用需要组织 Owner 或 OAuth 管理权限。组织是平台的权限单位，不能单凭这个词推断必须设立企业。拿到客户端标识后，同一平台组织内的成员可以在审核期间测试当前配置，审核通过后按流程发布。仅属于同一 ChatGPT 工作区不满足该测试条件。公开指南没有承诺审核时长，也未承诺个人提交一定获批。[审核与测试规则](https://developers.openai.com/siwc/request-client-id)

iPad 直连可由系统认证会话接收 HTTPS 回调。需要受控域名、Apple 关联域名权限及网站关联文件，交换授权码可在设备上完成。这条路径不要求常驻 PC。现有工程未配置相关域名，当前开发签名未包含对应权限。项目没有代用户注册、提交审核、发布源码或消耗套餐。

## 数据边界

- 纸间的普通会话、草稿、画布编辑数据和手写笔迹保存在 iPad 应用容器。设备系统备份遵循 iPadOS 设置。卸载前需另行备份重要资料。当前没有纸间云同步。
- 只有远端 Codex 工程任务提供工作站画布副本。保存由用户主动触发，作用范围是当前任务。恢复创建新本地副本。工作站上的任务历史由 Codex 管理。
- 即使以后完成登录，纸间也不会自动出现在 ChatGPT 历史里。可研究让用户自行[导出 ChatGPT 数据](https://help.openai.com/en/articles/7260999-exporting-your-chatgpt-history-and-data)，再通过本地导入保留旧记录。这只能提供某一时刻的副本，当前版本也没有导入功能。
- 以后自建同步服务时，用纸间自己的用户标识和会话标识管理访问。登录身份可用于账号关联，前提是用户明确选择。服务端不应持有用户的 ChatGPT 套餐令牌。

## 仍需确认的交叉场景

若要向官方核实，可使用以下问题。未向外发送。

> 纸间是运行在用户本人 iPad 上的免费个人项目，源代码由用户自行编译，模型请求从设备直接发出。能否使用面向个人本地项目的动态注册与回环回调？对于这种自签名的原生 iPadOS 应用，是否仍须走移动端 OAuth 应用审核、注册 HTTPS 回调，或另行申请套餐权限？
