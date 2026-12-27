package main

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

// Fixed upstream release. Updating it requires reviewing the new release assets
// and their published checksums, never a runtime lookup of "latest".
const (
	quickVersion     = "2026.12.2"
	quickAsset       = "cloudflared-windows-amd64.exe"
	quickDownloadURL = "https://github.com/cloudflare/cloudflared/releases/download/" + quickVersion + "/" + quickAsset
	quickAssetSize   = 56006800
	quickAssetHash   = "6957105acaf646bd45a85f651057bde93738a7124dc41d6324f8abfe530a7264"
)

var errQuickIntegrity = errors.New("Cloudflare 组件校验失败，已阻止运行。请检查本地缓存。")
var errQuickCache = errors.New("无法使用本地 Cloudflare 组件缓存，请检查磁盘空间与权限。")

func validQuickOrigin(s string) bool {
	raw, ok := strings.CutPrefix(s, "http://127.0.0.1:")
	if !ok || len(raw) > 5 {
		return false
	}
	port, e := strconv.Atoi(raw)
	return e == nil && port >= 1024 && port <= 65535 && strconv.Itoa(port) == raw
}

// GitHub redirects a pinned release asset to its own download hosts.
// Do not forward request state to any arbitrary Location.
func quickRedirect(req *http.Request, via []*http.Request) error {
	u := req.URL
	if len(via) > 3 || u.Scheme != "https" || u.User != nil || u.Fragment != "" ||
		(u.Host != "release-assets.githubusercontent.com" && u.Host != "objects.githubusercontent.com") {
		return errors.New("Cloudflare 组件下载地址无效。")
	}
	req.Header.Del("Referer")
	return nil
}

func checkQuickDigest(r io.Reader, size int64, expected string) error {
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(r, size+1))
	if err != nil || n != size || hex.EncodeToString(h.Sum(nil)) != expected {
		return errQuickIntegrity
	}
	return nil
}

var quickHostname = regexp.MustCompile("(?:^|[\\s\"|])https://([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\\.trycloudflare\\.com)[\\s\"|]")

// The release prints its address in a banner before the first connection.
// Keep just enough suffix to handle split writes, never emit subprocess logs.
type quickAnnouncement struct {
	found chan string
	tail  string
}

func (a *quickAnnouncement) Write(p []byte) (int, error) {
	if a.found != nil {
		a.tail += string(p)
		if m := quickHostname.FindStringSubmatch(a.tail); m != nil {
			a.found <- "wss://" + m[1]
			a.found = nil
			a.tail = ""
		} else if len(a.tail) > 256 {
			a.tail = a.tail[len(a.tail)-256:]
		}
	}
	return len(p), nil
}

func quickHasPID(path string, pid int) bool {
	f, e := os.Open(path)
	if e != nil {
		return false
	}
	defer f.Close()
	data, e := io.ReadAll(io.LimitReader(f, 32))
	return e == nil && len(data) < 32 && strings.TrimSpace(string(data)) == strconv.Itoa(pid)
}

// The PID file is created only after the first successful edge connection.
func awaitQuick(ctx context.Context, addr <-chan string, pidFile string, pid int, done <-chan struct{}) (string, error) {
	tick := time.NewTicker(150 * time.Millisecond)
	defer tick.Stop()
	var base string
	for {
		select {
		case <-ctx.Done():
			return "", ctx.Err()
		case <-done:
			return "", errors.New("Cloudflare 已退出。请检查网络及桌面环境。")
		case base = <-addr:
			addr = nil
		case <-tick.C:
			if base != "" && quickHasPID(pidFile, pid) {
				select {
				case <-ctx.Done():
					return "", ctx.Err()
				case <-done:
					return "", errors.New("Cloudflare 连接已关闭。")
				default:
					return base, nil
				}
			}
		}
	}
}

func quickEnv(root string) []string {
	// Explicit allow-list. No inherited TUNNEL_*, proxy credentials, auth
	// tokens, PATH overrides, logging options, or cloudflared home.
	env := []string{"HOME=" + root, "USERPROFILE=" + root, "LOCALAPPDATA=" + root,
		"APPDATA=" + root, "TEMP=" + root, "TMP=" + root, "XDG_CONFIG_HOME=" + root}
	for _, name := range []string{"SystemRoot", "SystemDrive", "WINDIR"} {
		if val := os.Getenv(name); val != "" {
			env = append(env, name+"="+val)
		}
	}
	return env
}

// The Windows owner must explicitly approve this action in the panel first.
// The only accepted upstream is the plugin's ephemeral loopback HTTP origin.
func openQuick(ctx context.Context, localURL string, progress func(string)) (string, <-chan struct{}, error) {
	if !validQuickOrigin(localURL) {
		return "", nil, errors.New("纸间本机中继地址无效。")
	}
	if err := ctx.Err(); err != nil {
		return "", nil, err
	}
	if progress == nil {
		progress = func(string) {}
	}
	exe, err := quickExecutable(ctx, progress)
	if err != nil {
		if ctx.Err() != nil {
			return "", nil, ctx.Err()
		}
		return "", nil, err
	}
	// On Windows this is a read-only, deny-write and deny-delete handle.
	defer exe.Close()
	root, err := os.MkdirTemp(filepath.Dir(exe.Name()), "run-")
	if err != nil {
		return "", nil, errQuickCache
	}
	config := filepath.Join(root, "config.yml")
	pidFile := filepath.Join(root, "ready.pid")
	if os.WriteFile(config, []byte("{}\n"), 0600) != nil {
		os.RemoveAll(root)
		return "", nil, errQuickCache
	}
	progress("正在连接 Cloudflare 临时隧道…")
	session, cancel := context.WithCancel(ctx)
	cmd := exec.CommandContext(session, exe.Name(), "tunnel", "--no-autoupdate", "--config", config,
		"--pidfile", pidFile, "--metrics", "127.0.0.1:0", "--url", localURL)
	cmd.Dir = root
	cmd.Env = quickEnv(root)
	cmd.WaitDelay = 2 * time.Second
	addr := make(chan string, 1)
	observer := &quickAnnouncement{found: addr}
	cmd.Stderr, cmd.Stdout = observer, observer
	release, err := startDirectProcess(cmd)
	if err != nil {
		cancel()
		os.RemoveAll(root)
		if ctx.Err() != nil {
			return "", nil, ctx.Err()
		}
		return "", nil, errors.New("无法启动 Cloudflare 组件。请检查系统策略，ARM64 需 Windows 11 的 x64 仿真。")
	}
	done := make(chan struct{})
	go func() {
		_ = cmd.Wait()
		release()
		os.RemoveAll(root)
		close(done)
		cancel()
	}()
	ready, stopWaiting := context.WithTimeout(ctx, 65*time.Second)
	defer stopWaiting()
	base, err := awaitQuick(ready, addr, pidFile, cmd.Process.Pid, done)
	if err != nil {
		cancel()
		<-done
		if ctx.Err() != nil {
			return "", nil, ctx.Err()
		}
		if errors.Is(err, context.DeadlineExceeded) {
			return "", nil, errors.New("等待 Cloudflare 连接超时，请确认网络允许出站 443 和 7844。")
		}
		return "", nil, err
	}
	return base, done, nil
}
