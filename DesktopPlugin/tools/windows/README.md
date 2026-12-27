# Windows 桌面版运行时核对

这是开发者诊断目录。插件无需调用 PowerShell，也不依赖 Node。

2026 年 12 月 27 日，按照 [OpenAI Windows 部署指南](https://learn.chatgpt.com/docs/enterprise/windows-deployment) 的离线安装链接，读取 [x64 MSIX](https://persistent.oaistatic.com/codex-app-prod/ChatGPT-x64.msix) 和 [Arm64 MSIX](https://persistent.oaistatic.com/codex-app-prod/ChatGPT-arm64.msix) 的 ZIP64 中央目录与 `AppxManifest.xml`。两个包在本次检查中均为 `26.1218.6710.0`。包名为 `OpenAI.Codex`，发布者为 `CN=50BDFD77-8903-4850-9FFE-6E8522F64D5B`。安装链接随官方发布更新。

| 相对当前用户 MSIX 安装目录的路径 | 观察结果 |
| --- | --- |
| `app\Codex.exe` | 桌面图形应用 |
| `app\resources\codex.exe` | 随附的命令行程序，插件启动 App Server 时使用此路径 |
| `app\resources\cua_node\bin\node.exe` | 两个包中唯一名为 node.exe 的运行时 |

两个包中均未找到 openssl.exe。以上路径来自发布包目录，今后可能变动。[本地插件文档](https://developers.openai.com/plugins/deploy/desktop-only)提供 `${PLUGIN_ROOT}` 用于定位插件自己的文件，没有承诺桌面版内置程序的固定路径。

## 升级自测

1. 在安装了桌面应用的 Windows 用户环境中，用 Windows PowerShell 5.1 从本目录执行 `& .\resolve-runtime.ps1 -CodexOnly`。它只读取当前用户的应用包登记和文件属性，不读取账号、不调用目标程序、不启动网络服务。省略参数可额外核对 Node 路径。此脚本只接受上表所列发布者的正常 Store 包和本地固定卷。系统限制访问或版本变化均可能导致检查失败。
2. 在没有 Windows 设备时，可从部署指南重新取得两个架构的链接，使用 HTTPS Range 各取末尾 2 MiB，读取 ZIP64 目录末端记录指向的中央目录。按目录列出以 `/codex.exe` 和 `/node.exe` 结尾的项，并依照 `AppxManifest.xml` 项的本地文件头偏移、压缩尺寸和压缩方式提取清单，核对 Identity 的 Name、Publisher、Version、ProcessorArchitecture。目录变大时按记录中的实际长度获取。

本次已复核发布包的路径和清单，未在 Windows 上运行 PowerShell 诊断或验证安装目录的运行权限。目录核对无法替代 Windows 实机测试。
