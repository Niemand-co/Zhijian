package main

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"time"
)

// A random, non-secret label to correlate changed tunnel addresses on the same
// PC. Never derive it from hardware, credentials, or a user's account name.
// This identifier alone never reassigns conversations on iPad.
func machineLabel(dir string) (string, error) {
	if err := os.MkdirAll(dir, 0700); err != nil {
		return "", err
	}
	path := filepath.Join(dir, "relay-label-v1")
	if raw, err := os.ReadFile(path); err == nil {
		if len(raw) != 16 {
			return "", errors.New("电脑标识损坏")
		}
		return base64.RawURLEncoding.EncodeToString(raw), nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return "", err
	}
	data := make([]byte, 16)
	rand.Read(data)
	f, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return "", err
	}
	_, err = f.Write(data)
	closeErr := f.Close()
	if err != nil {
		return "", err
	}
	if closeErr != nil {
		return "", closeErr
	}
	return base64.RawURLEncoding.EncodeToString(data), nil
}

type publicCallbacks struct {
	progress func(string)
	approve  func(context.Context, string) bool
	ready    func(Pairing) error
	bound    func()
}

type tunnelFunc func(context.Context, string, func(string)) (string, <-chan struct{}, error)

// A single owner is responsible for stopping all three components on any exit.
// The confirmation window starts when the QR is ready, not during the download.
func runPublic(parent context.Context, exe, label string, callbacks publicCallbacks, tunnel tunnelFunc) error {
	if callbacks.approve == nil || callbacks.ready == nil || callbacks.bound == nil || callbacks.progress == nil || len(label) != 22 {
		return errors.New("缺少电脑端配对确认。")
	}
	ctx, cancel := context.WithTimeout(parent, 24*time.Hour)
	defer cancel()
	var mu sync.Mutex
	var expiry time.Time
	var paired bool
	var timer *time.Timer
	defer func() {
		mu.Lock()
		if timer != nil {
			timer.Stop()
		}
		mu.Unlock()
	}()
	accept := func(prompt context.Context, code string) bool {
		mu.Lock()
		until := expiry
		active := !paired && time.Now().Before(until)
		mu.Unlock()
		if !active {
			return false
		}
		consent, stop := context.WithDeadline(prompt, until)
		defer stop()
		if !callbacks.approve(consent, code) {
			return false
		}
		mu.Lock()
		defer mu.Unlock()
		if consent.Err() != nil || ctx.Err() != nil || paired || !time.Now().Before(until) {
			return false
		}
		paired = true
		timer.Stop()
		callbacks.bound()
		return true
	}
	pair, localDone, err := startProtected(ctx, exe, accept)
	if err != nil {
		return err
	}
	defer func() { cancel(); <-localDone }()
	go func() { <-localDone; cancel() }()
	origin, admission, originDone, err := startRelayOrigin(ctx, pair)
	if err != nil {
		return err
	}
	defer func() { cancel(); <-originDone }()
	go func() { <-originDone; cancel() }()
	base, tunnelDone, err := tunnel(ctx, origin, callbacks.progress)
	if err != nil {
		return err
	}
	defer func() { cancel(); <-tunnelDone }()
	if ctx.Err() != nil {
		return errors.New("服务已关闭。")
	}
	pair.Type = "zhijian-relay-v1"
	pair.URL = base
	pair.Admission = admission
	pair.RelayID = label
	mu.Lock()
	expiry = time.Now().Add(90 * time.Second)
	timer = time.AfterFunc(90*time.Second, func() {
		mu.Lock()
		defer mu.Unlock()
		if !paired {
			cancel()
		}
	})
	mu.Unlock()
	if err := callbacks.ready(pair); err != nil {
		return err
	}
	select {
	case <-ctx.Done():
	case <-tunnelDone:
	}
	mu.Lock()
	expired := !paired && !time.Now().Before(expiry)
	mu.Unlock()
	if expired {
		return errors.New("配对码已过期。请重新开启连接。")
	}
	return errors.New("公网连接已结束。请重新开启后再扫码。")
}
