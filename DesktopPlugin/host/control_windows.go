package main

import (
	"os"
	"os/exec"
	"syscall"
	"time"
	"unsafe"
)

const (
	windowClass = "Zhijian.IPad.Panel.v1"
	msgShow     = 0x8021
	msgState    = 0x8022
	msgStop     = 0x8023
	msgUpdate   = 0x8024
	idle        = 1
	connecting  = 2
	connected   = 3
	stopping    = 4
)

var user = syscall.NewLazyDLL("user32.dll")

func findPanel() uintptr {
	w, _, _ := user.NewProc("FindWindowW").Call(uintptr(unsafe.Pointer(wide(windowClass))), 0)
	return w
}
func askPanel(hwnd uintptr, msg uintptr) uintptr {
	var result uintptr
	ok, _, _ := user.NewProc("SendMessageTimeoutW").Call(hwnd, msg, 0, 0, 2, 1600, uintptr(unsafe.Pointer(&result)))
	if ok == 0 {
		return 0
	}
	return result
}
func control(action string) (string, bool) {
	hwnd := findPanel()
	if action == "open_panel" {
		if hwnd == 0 {
			file, err := os.Executable()
			if err != nil {
				return "无法找到连接面板。", false
			}
			cmd := exec.Command(file, "--panel")
			if cmd.Start() != nil {
				return "无法启动本机窗口，请检查 Windows 应用策略。", false
			}
			cmd.Process.Release()
			for i := 0; i < 50 && hwnd == 0; i++ {
				time.Sleep(100 * time.Millisecond)
				hwnd = findPanel()
			}
			if hwnd == 0 {
				return "面板尚未就绪，请检查 Windows 桌面。", false
			}
		}
		if askPanel(hwnd, msgShow) != 0 {
			return "已打开纸间面板。请在电脑上确认网络和连接状态。", true
		}
	} else {
		if hwnd == 0 {
			return "纸间连接已关闭。", true
		}
		state := askPanel(hwnd, msgState)
		if action == "stop_connection" && state != idle {
			if askPanel(hwnd, msgStop) == 0 {
				return "无法确认停止，请在电脑上关闭纸间面板。", false
			}
			for i := 0; i < 50; i++ {
				if findPanel() != hwnd {
					return "原纸间连接已关闭。", true
				}
				if askPanel(hwnd, msgState) == idle {
					return "纸间连接已停止。", true
				}
				time.Sleep(100 * time.Millisecond)
			}
			return "已要求停止，请在电脑上确认。", false
		}
		switch state {
		case idle:
			return "面板已打开，纸间连接已关闭。", true
		case connecting:
			return "正在启动纸间连接。", true
		case connected:
			return "纸间连接已开启。是否已在 iPad 上配对，请在 iPad 的电脑列表中确认。", true
		case stopping:
			return "正在停止纸间连接。", true
		}
	}
	return "连接面板未响应，请在电脑上检查。", false
}
