package main

import (
	"context"
	"crypto/tls"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"syscall"
	"time"
	"unsafe"
)

func quickCacheFile() (string, error) {
	root, err := os.UserCacheDir()
	vol := filepath.VolumeName(root)
	if err != nil || !filepath.IsAbs(root) || len(vol) != 2 {
		return "", errQuickCache
	}
	drive, err := syscall.UTF16PtrFromString(vol + "\\")
	if err != nil {
		return "", errQuickCache
	}
	kind, _, _ := syscall.NewLazyDLL("kernel32.dll").NewProc("GetDriveTypeW").Call(uintptr(unsafe.Pointer(drive)))
	if kind != 3 {
		return "", errQuickCache
	} // DRIVE_FIXED
	for _, dir := range []string{"", "Zhijian", "QuickTunnel", quickVersion} {
		root = filepath.Join(root, dir)
		if dir != "" {
			if err := os.Mkdir(root, 0700); err != nil && !os.IsExist(err) {
				return "", errQuickCache
			}
		}
		path, err := syscall.UTF16PtrFromString(root)
		if err != nil {
			return "", errQuickCache
		}
		attr, err := syscall.GetFileAttributes(path)
		if err != nil || attr&syscall.FILE_ATTRIBUTE_REPARSE_POINT != 0 || attr&syscall.FILE_ATTRIBUTE_DIRECTORY == 0 {
			return "", errQuickCache
		}
	}
	return filepath.Join(root, quickAsset), nil
}

// Read the same file we will execute. Do not follow a link or allow writes
// or replacement while checking the contents and creating the process.
func quickLocked(path string) (*os.File, error) {
	name, err := syscall.UTF16PtrFromString(path)
	if err != nil {
		return nil, errQuickCache
	}
	h, err := syscall.CreateFile(name, syscall.GENERIC_READ, syscall.FILE_SHARE_READ, nil,
		syscall.OPEN_EXISTING, syscall.FILE_FLAG_OPEN_REPARSE_POINT, 0)
	if err != nil {
		if os.IsNotExist(err) {
			return nil, os.ErrNotExist
		}
		return nil, errQuickCache
	}
	f := os.NewFile(uintptr(h), path)
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Size() != quickAssetSize ||
		checkQuickDigest(f, quickAssetSize, quickAssetHash) != nil {
		f.Close()
		return nil, errQuickIntegrity
	}
	return f, nil
}

func quickExecutable(ctx context.Context, progress func(string)) (*os.File, error) {
	path, err := quickCacheFile()
	if err != nil {
		return nil, err
	}
	progress("正在校验本机 Cloudflare 组件…")
	f, err := quickLocked(path)
	if !errors.Is(err, os.ErrNotExist) {
		return f, err
	}
	if err := fetchQuick(ctx, path, progress); err != nil {
		return nil, err
	}
	progress("正在校验下载的 Cloudflare 组件…")
	return quickLocked(path)
}

func fetchQuick(ctx context.Context, path string, progress func(string)) error {
	progress("首次下载 Cloudflare 组件，约 56 MB…")
	ctx, cancel := context.WithTimeout(ctx, 20*time.Minute)
	defer cancel()
	// Independent client. No ambient proxy, cookies, user credentials, or
	// previously configured transports. Redirects must remain on GitHub's CDN.
	transport := &http.Transport{
		DialContext:         (&net.Dialer{Timeout: 15 * time.Second}).DialContext,
		TLSClientConfig:     &tls.Config{MinVersion: tls.VersionTLS12},
		TLSHandshakeTimeout: 15 * time.Second, ResponseHeaderTimeout: 30 * time.Second,
		DisableCompression: true, DisableKeepAlives: true,
	}
	defer transport.CloseIdleConnections()
	client := http.Client{Transport: transport, CheckRedirect: quickRedirect}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, quickDownloadURL, nil)
	failed := errors.New("未能下载 Cloudflare 组件。请检查能否访问 GitHub 发布页并重试。")
	if err != nil {
		return failed
	}
	req.Header.Set("User-Agent", "Zhijian-iPad-Plugin")
	res, err := client.Do(req)
	if err != nil {
		return failed
	}
	defer res.Body.Close()
	if res.StatusCode != http.StatusOK {
		return failed
	}
	if res.ContentLength >= 0 && res.ContentLength != quickAssetSize {
		return errQuickIntegrity
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), "asset-*.part")
	if err != nil {
		return errQuickCache
	}
	defer func() { tmp.Close(); os.Remove(tmp.Name()) }()
	idle := time.AfterFunc(60*time.Second, cancel)
	defer idle.Stop()
	body := io.LimitReader(res.Body, quickAssetSize+1)
	buf := make([]byte, 64<<10)
	total, last := 0, 0
	for {
		n, readErr := body.Read(buf)
		if n > 0 {
			idle.Reset(60 * time.Second)
			total += n
			if total > quickAssetSize {
				return errQuickIntegrity
			}
			if _, err := tmp.Write(buf[:n]); err != nil {
				return errQuickCache
			}
			if step := total * 20 / quickAssetSize; step > last {
				progress(fmt.Sprintf("正在下载 Cloudflare 组件… %d%%", step*5))
				last = step
			}
		}
		if readErr == io.EOF {
			break
		}
		if readErr != nil {
			return failed
		}
	}
	if total != quickAssetSize {
		return failed
	}
	if _, err := tmp.Seek(0, io.SeekStart); err != nil {
		return errQuickCache
	}
	if err := checkQuickDigest(tmp, quickAssetSize, quickAssetHash); err != nil {
		return err
	}
	if tmp.Close() != nil {
		return errQuickCache
	}
	if ctx.Err() != nil {
		return failed
	}
	if os.Rename(tmp.Name(), path) != nil {
		return errQuickCache
	}
	return nil
}
