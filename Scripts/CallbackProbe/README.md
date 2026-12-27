# iPad 模拟器本机回环实验

独立测试应用只访问自己监听的 IPv4 回环地址，随机选择端口。页面只返回一个 302 跳转。回调由应用内的 NWListener 接收，逐字比对路径与一次性测试值后关闭浏览器和监听器。ASWebAuthenticationSession 的自定义 URL scheme 仅为占位，测试中不会跳转到该 scheme。

在 Apple 芯片的 Mac 上运行 `Scripts/CallbackProbe/build.sh`，它会输出临时应用路径。使用单独创建的 iPadOS 27.3 模拟器安装该应用并启动 `dev.localtests.ink.callbackprobe`。如果出现权限提示，停止实验。页面显示 `PASS` 和 `Listener stopped` 即通过。运行日志在该测试应用的临时目录 `probe.log` 中，不含测试值。完成后删除临时模拟器和脚本创建的临时构建目录。

在 iPad 第十代模拟器上观察到浏览器成功执行重定向，应用收到并消耗测试值，监听器随即停止。此结果仅说明本机 HTTP 回环在该模拟器可行。外部提供方允许的回调地址、真实身份验证和真机行为均未验证。
