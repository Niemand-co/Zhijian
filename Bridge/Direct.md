# 纸间与 Codex 直连

只使用 Windows 桌面客户端时，可以直接使用[纸间 Windows 插件](../DesktopPlugin/README.md)，在图形窗口中开关连接。已使用插件时无需执行本页的命令行步骤。

每台电脑运行一个官方 Codex App Server。iPad 与它直接交换 Codex 的 WebSocket 消息。启动器提供加密、临时配对码和二维码窗口。打开时无需预选工程，同一个 iPad 可以分别添加多台电脑。此功能使用[官方 App Server 协议](https://learn.chatgpt.com/docs/app-server)，其中 WebSocket 仍属实验功能。

## 第一次连接

1. 在电脑上准备 Node.js 22.13 或更新版本和近期的 Codex CLI。Windows 推荐安装 [Node.js LTS](https://nodejs.org/en/download) 与 [Git for Windows](https://gitforwindows.org/)，后者提供生成临时证书所需的 OpenSSL。Windows 在命令提示符确认 `codex --version`，缺少 CLI 时可运行 `npm install -g @openai/codex`。Mac 启动器也会尝试查找 ChatGPT 应用内附带的 Node.js 和 Codex。
2. 在这台电脑的 Codex CLI 确认登录方式。执行 `codex login status`，若尚未登录，执行 `codex login` 并完成浏览器授权。各台电脑使用各自的 Codex 账号与额度。查看[官方登录说明](https://learn.chatgpt.com/docs/auth)。
3. iPad 与电脑接入同一可信私网。Windows 解压整个包，双击 `Start-Codex-Direct.cmd`。Mac 双击 `启动 Codex 直连.command`。核对终端里的私网地址和权限说明。只有明确输入 `YES` 并回车，才会启动服务。直接回车取消。
4. 在 iPad 纸间里进入「远端 Codex → 添加电脑 → 扫描电脑配对码」，扫描电脑上「纸间 · Codex 直连」的二维码。核对地址和终端中的证书指纹，点「验证并保存」。在远端 Codex 里选择这台电脑，查看其项目和任务。另一台电脑按同样的步骤添加。
5. 扫码后可以关闭二维码窗口。终端需保持运行，电脑需保持在线。按回车可以再次显示二维码，输入 `M` 并回车可查看手动连接信息。按 Ctrl+C 结束服务并断开连接。

## 连接与权限

- 配对码授予持有者访问该用户的完整 Codex App Server 的权限，包括项目、对话及可用的本机工具。纸间当前通过客户端请求只读任务，但拥有配对码的其他客户端也能直接向 Codex 请求执行操作。请勿共享、转发或截图。怀疑泄露时立即在终端退出并重新启动。
- 启动器在本机回环地址运行官方 CLI，用临时生成的随机令牌启用认证。只有本机验证未授权连接会被拒绝后，才会在选定的私网 IPv4 地址上开放加密端口 TCP 8788。消息传输使用 WSS，iPad 核对二维码中的证书指纹。启动器不安装受信任根证书，不修改防火墙，也不会自动启动。不要映射到公网。
- 本次启动的凭据在服务退出后失效。每次重启都会更新二维码和证书，需重扫并核对新指纹。同一地址下，确认仍是原电脑和原账号时可选择「已核对是原电脑，保留任务和画布关联」。换电脑或账号时请选「作为另一台电脑重新连接」。如果电脑地址变了，纸间将它当作新电脑，原画布可从本地历史中打开。
- 直连模式的画布保存在 iPad。主动发送的引用图会交给对应的电脑。需要手动备份可编辑画布时，可继续使用原有的单项目工作站。
- 官方桌面端显示的[远程控制二维码](https://learn.chatgpt.com/docs/remote-connections)用于官方应用配对。添加到纸间时请使用本启动器生成的二维码。

## 遇到问题

若列表为空，请先确认当前操作系统账号、Codex 账号、工作区及 CLI 的项目列表。Windows 和 WSL 可能分别保存会话。仅存在于其他环境或尚未登记的文件夹不一定出现在当前 App Server 项目列表中。

有多张网卡时，用本机实际私网 IPv4 代替下方示例，在解压目录中执行命令，核对地址后再确认。不要输入公网地址。

Windows PowerShell

```powershell
$env:CANVAS_BIND = '192.168.1.50'
.\Start-Codex-Direct.cmd
```

Mac 终端

```sh
CANVAS_BIND=192.168.1.50 './启动 Codex 直连.command'
```

如果 Windows 弹出防火墙授权，请仅允许所需的专用网络连接。若 iPad 无法联网，检查纸间的本地网络权限、电脑是否休眠、双方是否处于相互隔离的访客网络。若需手动连接，请输入终端显示的 `wss://` 地址、专用配对码及完整证书指纹。无需在 iPad 填写 ChatGPT 密码或 API 密钥。

## 开发验证

Mac 上使用 Codex CLI 0.180.0-alpha.5.1 与隔离的临时目录，验证了带认证的本机 WSS 连接、错误证书指纹、错误连接码、创建和列出临时项目、停止时断开连接。Mac 和 Windows 两种二维码均经 Apple Core Image 解码比对。未在 Windows 实机或跨机器网络环境验证。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
TEST_REAL_CLI=1 node --test Bridge/test/direct.test.mjs
```
