//go:build installer

// This file is compiled with msix_windows.go alone. It is not part of the
// installed MCP server and never opens the listener or touches model settings.
package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"time"
	"unsafe"
)

const name = "zhijian-local"
const plugin = "zhijian-ipad@zhijian-local"

var digest string // hashes of the exact packages produced alongside this installer
var required = []string{
	".agents/plugins/marketplace.json",
	"plugins/zhijian-ipad/plugin.json",
	"plugins/zhijian-ipad/mcp.json",
	"plugins/zhijian-ipad/skills/ipad-connection/SKILL.md",
	"plugins/zhijian-ipad/bin/zhijian-ipad.exe",
}

func intact(dir string) bool {
	h := sha256.New()
	for _, item := range required {
		data, e := os.ReadFile(filepath.Join(dir, item))
		if e != nil {
			return false
		}
		x := sha256.Sum256(data)
		h.Write(x[:])
	}
	return hex.EncodeToString(h.Sum(nil)) == digest
}
func dialog(message string, flags uintptr) uintptr {
	r, _, _ := syscall.NewLazyDLL("user32.dll").NewProc("MessageBoxW").Call(0, uintptr(unsafe.Pointer(wide(message))), uintptr(unsafe.Pointer(wide("纸间 · 安装到 Codex"))), flags)
	return r
}
func pluginCmd(file string, result any, args ...string) bool {
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, file, append(append([]string{"plugin"}, args...), "--json")...)
	cmd.Dir = os.TempDir()
	cmd.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: 0x08000000}
	data, err := cmd.Output()
	return err == nil && json.Unmarshal(data, result) == nil
}
func main() {
	file, e := os.Executable()
	dir := filepath.Dir(file)
	if e != nil || len(filepath.VolumeName(dir)) != 2 || !intact(dir) {
		dialog("请将完整压缩包解压到本机固定目录后再打开。插件文件缺失或被更改。", 16)
		return
	}
	exe, e := desktopExe()
	if e != nil {
		dialog(e.Error(), 16)
		return
	}
	if dialog("要使用当前 Windows 账号的 Codex 安装「纸间 · 连接 iPad」吗？\n\n将登记本地插件来源 zhijian-local 并启用插件。安装不会开启连接。请保留此目录。\n\n"+dir, 4|32|256) != 6 {
		return
	}
	var list struct{ Marketplaces []struct{ Name, Root string } }
	if !pluginCmd(exe, &list, "marketplace", "list") {
		dialog("无法读取本地插件来源，请更新桌面应用或参考随包说明手动安装。", 16)
		return
	}
	found := false
	for _, entry := range list.Marketplaces {
		if entry.Name != name {
			continue
		}
		if !strings.EqualFold(filepath.Clean(entry.Root), dir) {
			dialog("已有同名来源指向别处，未替换。请使用原安装目录或在 Codex 中管理已有来源。", 48)
			return
		}
		found = true
	}
	if !found {
		var added struct{ MarketplaceName, InstalledRoot string }
		if !pluginCmd(exe, &added, "marketplace", "add", dir) || added.MarketplaceName != name || !strings.EqualFold(filepath.Clean(added.InstalledRoot), dir) {
			dialog("未能确认插件来源。请重启 Codex，在插件目录中检查「纸间 · 本地插件」。", 48)
			return
		}
	}
	var installed struct{ PluginID string }
	if !pluginCmd(exe, &installed, "add", plugin) || installed.PluginID != plugin {
		dialog("已添加本地来源，请重启 Codex，在插件目录选择「纸间 · 本地插件」，点「安装」。", 48)
		return
	}
	dialog("插件已安装，连接保持关闭。\n\n请重启 Codex，在 Windows 本地新对话中选择「纸间 · 连接 iPad」，发送「打开纸间连接面板」。", 64)
}
