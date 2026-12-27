# 用 Windows 的 Codex 连接纸间

纸间 0.3.0 用户如果要看到这台电脑的多个本地项目，请使用 [Codex 直连包和操作指南](Direct.md)，打开 `Start-Codex-Direct.cmd`。下面介绍单项目工作站的用法。

适用于纸间 iPad 开发版 0.2.1。把整个压缩包解压到 Windows 本地，保留 `Start-Zhijian.cmd` 和旁边的 `Bridge` 文件夹。这个包不含账号、证书、开发者密钥或用户对话。

## 第一次使用

1. 在 Windows 本机安装 [Node.js](https://nodejs.org/en/download) 22.13 或更新的 LTS 版本、[Git for Windows](https://gitforwindows.org/) 和 [Codex CLI](https://learn.chatgpt.com/docs/enterprise/windows-deployment)。Git 的默认安装目录包含此工具所用的 OpenSSL。安装完后新开命令提示符。
2. 输入 `node --version` 和 `codex --version`。若没有 Codex CLI，可以在命令提示符里执行 `npm install -g @openai/codex`。只有桌面版或只在 WSL 里装过 CLI 时，请确认 Windows 这一侧也能找到命令。
3. 执行 `codex login status`。若没有登录，请执行 `codex login`，在浏览器用自己的 ChatGPT 账号完成登录。首次使用时先在目标工程目录单独启动一次 `codex`，完成 Windows 环境初始化并退出。请在可信工程使用。[官方登录说明](https://learn.chatgpt.com/docs/auth)
4. 将 iPad 和 Windows 接入同一可信局域网。双击 `Start-Zhijian.cmd`，选择一个具体工程。也可以把工程文件夹拖到该启动器上。默认只读，不启用纸间的独立 API 模式。若主机 Codex 自己使用 API 密钥，调用仍按该账号的 API 方式计费。
5. 在纸间「设置 → 扫描纸间工作站码」扫描电脑上「纸间 · 工作站配对」窗口。核对电脑显示的地址后点「验证并保存」，再从左侧栏打开「远端 Codex 任务」。配对后可以先刷新账号与用量、查看任务列表，这两步不发送模型消息。
6. 保持电脑唤醒且启动器窗口运行。退出时在终端按 Ctrl+C。重启后配对码和证书会更新，需重新扫码。不要发送配对码或截图给他人。

## 连接不成功时

- 没有二维码时，在启动器终端输入 `M` 并回车，手动填写 HTTPS 地址、配对码和 64 位证书指纹。配对信息只在自己的设备使用。桌面版 ChatGPT 的「批准远程控制」二维码属于[官方应用配对](https://learn.chatgpt.com/docs/remote-connections)。
- 无法连接时，确认 iPad 给纸间开放了本地网络权限，电脑和 iPad 之间没有访客网络隔离。Windows 防火墙如有提示，仅允许可信专用网络上所需的 Node.js 连接。默认端口为 TCP 8787。不要关闭防火墙或做公网端口映射。
- 主机有虚拟网卡或多张网卡时，打开解压目录，在 PowerShell 中把以下地址替换为电脑自己的实际私网 IPv4，然后指定项目路径运行。

```powershell
$env:CANVAS_BIND = '192.168.1.50'
.\Start-Zhijian.cmd 'D:\Projects\My Project'
```

- 任务列表为空时，先确认 Windows 账号、Codex 账号及工作区、工程完整路径。这个桥只列出当前 CLI 可见的项目会话，已有的 WSL 会话、云任务或其他目录的会话不保证可见。不要在两个客户端同时操作同一个任务。
- 如果 Git 安装在其他目录，请将提供 `req -addext` 的 OpenSSL 加入 PATH。出现「未找到 Codex」时，确保当前 Windows 用户能使用 `codex.exe` 或标准 npm 全局安装。

在远端任务里，可以用画布「… → 保存画布到工作站」。文件默认保存在当前 Windows 用户目录的 `AppData\Local\Zhijian\Boards`。这个操作只保存当前任务的画布及关联素材。普通对话保留在 iPad。

## 验证范围

Mac 上进行过启动器逻辑、二维码生成和独立解码、配对协议、回环 HTTPS、工作站画布和 Codex CLI 测试。尚未在真实 Windows 桌面上验证窗口显示、网络访问及 iPad 扫码。
