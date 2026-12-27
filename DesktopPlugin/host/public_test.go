package main

import (
	"context"
	"errors"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

func TestPublicLifecycleWithoutInternet(t *testing.T) {
	if testing.Short() || os.Getenv("TEST_REAL_CLI") != "1" {
		t.Skip("needs isolated native codex")
	}
	dir := t.TempDir()
	first, e := machineLabel(dir)
	again, e2 := machineLabel(dir)
	second, e3 := machineLabel(t.TempDir())
	if e != nil || e2 != nil || e3 != nil || first != again || len(first) != 22 || second == first {
		t.Fatal("computer labels")
	}
	exe, e := exec.LookPath("codex")
	if e != nil {
		t.Fatal(e)
	}
	for _, k := range []string{"HOME", "CODEX_HOME", "USERPROFILE", "TMPDIR", "TEMP", "TMP", "XDG_CONFIG_HOME"} {
		t.Setenv(k, dir)
	}
	t.Setenv("OPENAI_BASE_URL", "http://127.0.0.1:1/v1")
	ctx, cancel := context.WithTimeout(context.Background(), 8*time.Second)
	defer cancel()
	shows := 0
	fakeTunnel := func(ctx context.Context, local string, progress func(string)) (string, <-chan struct{}, error) {
		if !validQuickOrigin(local) {
			return "", nil, errors.New("not local")
		}
		// No Cloudflare processes or network requests. Just return a reserved name.
		closed := make(chan struct{})
		go func() { <-ctx.Done(); close(closed) }()
		return "wss://fixture.example", closed, nil
	}
	callbacks := publicCallbacks{
		progress: func(string) {},
		approve:  func(context.Context, string) bool { t.Error("unexpected prompt"); return false },
		bound:    func() { t.Error("unexpected binding") },
		ready: func(pair Pairing) error {
			shows++
			if pair.Type != "zhijian-relay-v1" || len(pair.Token) != 43 || len(pair.Admission) != 43 || pair.Admission == pair.Token || pair.RelayID != first || !strings.HasPrefix(pair.URL, "wss://fixture.example") {
				return errors.New("public pair format")
			}
			cancel()
			return nil
		},
	}
	err := runPublic(ctx, exe, first, callbacks, fakeTunnel)
	if shows != 1 || err == nil || ctx.Err() != context.Canceled {
		t.Fatal("unexpected session lifecycle", err)
	}
}
