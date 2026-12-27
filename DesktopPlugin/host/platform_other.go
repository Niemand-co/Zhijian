//go:build !windows

package main

// Build on macOS for local protocol tests only. A non-Windows host must
// never silently substitute a CLI from PATH or start a service.
func control(string) (string, bool) {
	return "请在装有 Codex 桌面客户端的 Windows 本地会话中使用。", false
}
func panel() {}
