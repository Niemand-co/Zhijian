# 纸间登录与外部试用

目标是让不同用户在自己的设备上授权自己的 ChatGPT 账号。下文是正式发布方案。0.4.0 开发构建只完成回调校验和配置检查，尚未开通真实登录。远端 Codex 直连使用电脑已有的登录方式，可以单独使用。示范域名 `app.example.com` 仅用于说明，不能直接登记。

## 登录与回调的先后顺序

先确认 OpenAI 注册资格，确定自己控制的 HTTPS 回调域名，将该地址与公共客户端一起登记。回调是登录流程的一部分。用户在系统浏览器授权后，纸间收到授权码，匹配本次请求的 state，通过 OAuth/OIDC SDK 和 PKCE 换取令牌，再验证 ID 令牌的签名、签发方、受众、过期时间和 nonce。所有检查通过后才能将用户标记为已登录。登录本身不授予[官方 Codex 远程设备配对权限](../Codex-remote-access.md)。

### 当前工程

- Xcode 的用户定义构建设置 `ZHIJIAN_CHATGPT_CLIENT_ID` 和 `ZHIJIAN_CHATGPT_REDIRECT_URL` 分别写入 Info.plist 的 `ChatGPTClientID` 和 `ChatGPTRedirectURL`。只填已登记的公开值，不填密码或客户端密钥。两个值当前留空。配置后仍需完成以下 SDK 集成。
- [回调组件](../../iPadCanvas/App/ChatGPTCallback.swift)定义系统浏览器应当接收的 HTTPS 主机和路径。每次浏览器尝试必须使用新的校验对象和由 SDK 产生的随机 state。它只会产出待交换的授权码。
- 运行 `bash Scripts/CallbackProbe/check.sh` 可离线测试回调。另加已签名应用的路径时，会检查以上两个公开值及关联域名签名，配置缺失时以非零状态退出。它不会连接 OpenAI，也不能代替检查线上关联文件和真实登录。
- 0.4.0 归档检查结果为未配置客户端 ID、已登记的回调地址、applinks 和 webcredentials。未发送任何真实授权请求，无令牌交换、套餐调用或设备授权。

## 先确定希望获得的权限

允许「使用 ChatGPT 继续」登录只解决身份识别。若要用用户本人的套餐完成 AI 请求，还需确认纸间已获相应的套餐权限，并在授权时征得该用户同意。未获该项权限时，界面只能显示「已登录，未启用套餐」。不同用户不能共用开发者的订阅，也不能访问对方的工作站。登录不会同步 ChatGPT 的私人对话或记忆。[账号和套餐](https://help.openai.com/en/articles/20001542-using-your-chatgpt-plan-in-other-apps-and-sites) [接入条款](https://openai.com/policies/sign-in-with-chatgpt-terms/)

OpenAI 为开源工具和本机个人项目提供[动态注册](https://developers.openai.com/siwc/token-sharing-open-source/sign-in)，其回调使用回环地址。个人自用与把同一原生安装包分发给其他用户的适用规则仍需分别确认。以下采用[官方原生移动端指南](https://developers.openai.com/siwc/native-mobile)的标准审核和直接 HTTPS 回调方案。不要把动态注册流程的回环地址、客户端标识或套餐权限直接套入正式客户端。

## 1. 检查申请入口

### 页面显示 Page not found 时

本次实测，Personal 组织打开该链接显示 Page not found，菜单也没有 OAuth apps。[官方申请指南](https://developers.openai.com/siwc/request-client-id)仍指向这个页面，说明缺少该菜单通常意味着所选组织尚未开通 Sign in with ChatGPT。仅凭 404 无法确认后台原因或断定申请已被拒绝。若菜单可见但不能创建客户端，再检查 Owner 或 OAuth apps 管理权限。

个人开发者可先通过 [OpenAI 帮助中心](https://help.openai.com/)确认当前组织和原生 iPad 客户端的适用流程，无需先购买域名。开源工具的动态注册由用户首次授权触发，不需要寻找名为 OSS Apps 的审核控制台。

### 确认接入方式

1. 打开 [OpenAI Platform 的 OAuth apps](https://platform.openai.com/oauth-apps)，选定负责发布的 Platform 组织。创建客户端需要该组织的 Owner 或 OAuth apps 管理权限。
2. 页面没有 OAuth apps 入口时，该组织可能尚未获开通。标准合作通道有限开放。[商业合作候补表](https://openai.com/form/sign-in-with-chatgpt-interest/)要求填写工作邮箱、公司和网站等信息，意向选择 `Sign in and ChatGPT plan use for AI requests`。这个表面向商业合作方。个人开源项目请按真实项目身份向 OpenAI 确认原生分发资格。无需虚构公司或先公开代码。
3. 拟向官方确认的问题如下。尚未代发。

> My Personal organization shows “Page not found” at https://platform.openai.com/oauth-apps. OAuth apps is also missing from the dashboard. Can you confirm whether Sign in with ChatGPT is enabled for this organization? I am building Zhijian (纸间), an iPadOS chat and drawing app. Each user would authorize their own ChatGPT plan, with requests sent directly from their device to OpenAI. Credentials would stay on the user's device, and conversations and canvases would be stored locally. Does the open-source dynamic registration flow apply to a self-built iPad app and to external TestFlight or App Store distribution? If a reviewed public OAuth client is required, how can an individual developer request both sign-in and ChatGPT plan usage for this app?

## 2. 设置 iPad 的回调

| 配置处 | 示例值 |
| --- | --- |
| 生产回调 | `https://app.example.com/oauth/callback` |
| 同一域名上的 Apple 关联文件 | `https://app.example.com/.well-known/apple-app-site-association` |
| Xcode → Signing & Capabilities → Associated Domains | 分别添加 `applinks:app.example.com`、`webcredentials:app.example.com` |
| 系统认证会话接收的地址 | 主机为 `app.example.com`，路径为 `/oauth/callback` |

使用自己控制的域名和有效的 HTTPS 证书。复制[网站关联文件模板](apple-app-site-association)，将两处示例应用标识都替换为最终签名的 `application-identifier`，包含 App ID Prefix 和 Bundle ID。若正式团队或应用标识改变，要一起更新。0.2.1 的开发签名中没有 Associated Domains，需要先让发布团队启用这项能力，再重新签名。

将文件部署到表中的 `.well-known` 路径。文件名没有 .json 后缀。直接返回 HTTP 200 和 JSON 内容，不使用登录页或重定向。[Apple 关联域名文档](https://developer.apple.com/documentation/xcode/supporting-associated-domains)

直接回到 iPad 时，可以用静态站点提供关联文件，App 自行完成授权码交换。无需在 Windows 主机运行网站。为未安装 App 的情况可提供不含第三方资源的回调提示页，不展示、转发或记录授权码，关闭该路径的查询串日志。Windows 工作站的私网地址与临时证书只用于工作站配对。

## 3. 注册、审核与发布

在 OAuth apps 选择 `Register app`，使用公共客户端，逐条登记精确的 HTTPS 回调，再选择 `Submit for review`。同一环境的 Web、iOS 和 Android 可以复用一个公共客户端，为不同平台登记各自的回调。开发和生产建议分开。不要把客户端密钥放进应用。

拿到客户端 ID 后，审核期间仅该 Platform 组织内的成员可测新客户端。审核通过后还要点 `Publish app`，外部用户才能使用这个已注册客户端。应另外确认套餐使用已获准。官方未承诺审核时长。[OpenAI 审核与发布流程](https://developers.openai.com/siwc/request-client-id)

## 4. App 实现与验收

- 在设置增加「使用 ChatGPT 继续」。用系统 `ASWebAuthenticationSession` 打开官方授权页，即使装有 ChatGPT 也使用系统浏览器。用户自行选账号及工作区，决定是否开放套餐。通过 Universal Link 回到纸间。
- 使用适合原生公共客户端的 OAuth 和 OpenID Connect 库。每次登录生成新的 state、nonce 和 PKCE 参数，严格验证回调、身份和实际授权。只在本机钥匙串保存令牌，排除同步与备份。支持取消、注销、撤销、过期重登、账号切换和用量管理。每个账号分开保存会话，现有本地数据不自动合并或上传。
- 先验证身份和套餐状态，再由用户主动发送一条请求。套餐不足时暂停，不自动改为独立 API 计费。分别测试拒绝套餐、撤销授权、离线重试和第二个外部账号。
- 给他人安装还要处理 Apple 分发。个人可以加入 [Apple Developer Program](https://developer.apple.com/help/account/basics/about-your-developer-account/)，再使用 [TestFlight 外部测试](https://developer.apple.com/help/app-store-connect/test-a-beta-version/invite-external-testers/)。若把第三方登录用作纸间主账号，请评估 [App Review 4.8](https://developer.apple.com/app-store/review/guidelines/) 的等效登录要求及例外。白板当前使用开发构建，生产发布前需落实 [tldraw 授权](https://tldraw.dev/community/license)。
