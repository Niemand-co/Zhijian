package main

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"syscall"
	"unsafe"
)

var kernel = syscall.NewLazyDLL("kernel32.dll")
var noDesktop = errors.New("未找到当前用户的 Codex 桌面版。请检查 Windows 安装或更新应用。")

func wide(s string) *uint16 { p, _ := syscall.UTF16PtrFromString(s); return p }

// Let Windows compute the package family from the published MSIX identity.
// Neither PATH, an environment override nor the selected project can supply the executable.
func desktopExe() (string, error) {
	type packageID struct {
		Reserved, Arch                         uint32
		Version                                uint64
		Name, Publisher, Resource, PublisherID *uint16
	}
	id := packageID{Name: wide("OpenAI.Codex"), Publisher: wide("CN=50BDFD77-8903-4850-9FFE-6E8522F64D5B")}
	var family [256]uint16
	size := uint32(len(family))
	rc, _, _ := kernel.NewProc("PackageFamilyNameFromId").Call(uintptr(unsafe.Pointer(&id)), uintptr(unsafe.Pointer(&size)), uintptr(unsafe.Pointer(&family[0])))
	if rc != 0 {
		return "", noDesktop
	}
	query := kernel.NewProc("GetPackagesByPackageFamily")
	var count, chars uint32
	rc, _, _ = query.Call(uintptr(unsafe.Pointer(&family[0])), uintptr(unsafe.Pointer(&count)), 0, uintptr(unsafe.Pointer(&chars)), 0)
	if rc != 122 || count < 1 || count > 1024 || chars < 1 || chars > 1024*1024 {
		return "", noDesktop
	}
	names := make([]*uint16, count)
	buf := make([]uint16, chars)
	rc, _, _ = query.Call(uintptr(unsafe.Pointer(&family[0])), uintptr(unsafe.Pointer(&count)), uintptr(unsafe.Pointer(&names[0])), uintptr(unsafe.Pointer(&chars)), uintptr(unsafe.Pointer(&buf[0])))
	if rc != 0 {
		return "", noDesktop
	}
	pathFor := kernel.NewProc("GetPackagePathByFullName")
	for _, name := range names[:count] {
		if name == nil {
			continue
		}
		var path [32768]uint16
		n := uint32(len(path))
		rc, _, _ = pathFor.Call(uintptr(unsafe.Pointer(name)), uintptr(unsafe.Pointer(&n)), uintptr(unsafe.Pointer(&path[0])))
		if rc != 0 {
			continue
		}
		root := syscall.UTF16ToString(path[:])
		if !filepath.IsAbs(root) || len(filepath.VolumeName(root)) != 2 || !strings.EqualFold(filepath.Base(filepath.Dir(root)), "WindowsApps") {
			continue
		}
		if !strings.HasPrefix(strings.ToLower(filepath.Base(root)), "openai.codex_") {
			continue
		}
		next, valid := root, true
		for _, component := range []string{"", "app", "resources", "codex.exe"} {
			next = filepath.Join(next, component)
			attrs, e := syscall.GetFileAttributes(wide(next))
			if e != nil || attrs&syscall.FILE_ATTRIBUTE_REPARSE_POINT != 0 {
				valid = false
				break
			}
		}
		if stat, err := os.Stat(next); valid && err == nil && stat.Mode().IsRegular() {
			return next, nil
		}
	}
	return "", noDesktop
}
