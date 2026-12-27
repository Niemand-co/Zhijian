package main

import (
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"
)

func TestQuickOriginAndCancellation(t *testing.T) {
	for _, s := range []string{"http://127.0.0.1:1024", "http://127.0.0.1:51194", "http://127.0.0.1:65535"} {
		if !validQuickOrigin(s) {
			t.Error("valid origin refused")
		}
	}
	for _, s := range []string{"http://localhost:3000", "https://127.0.0.1:8888", "http://127.0.0.1:65536", "http://[::1]:8800",
		"http://0.0.0.0:2345", "http://192.168.0.1:8788", "http://127.0.0.1:1023", "http://127.0.0.1:08000", "http://127.0.0.1:1234/", "http://127.0.0.1:1234?x", "http://127.0.0.1:1234@target.invalid", "http://127.0.0.1:1234\n"} {
		if validQuickOrigin(s) {
			t.Error("invalid origin accepted")
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if base, done, err := openQuick(ctx, "http://127.0.0.1:57249", nil); !errors.Is(err, context.Canceled) || base != "" || done != nil {
		t.Error("ignored cancellation")
	}
	if runtime.GOOS != "windows" {
		if base, done, err := openQuick(context.Background(), "http://127.0.0.1:57249", nil); err == nil || base != "" || done != nil {
			t.Error("unsupported host did not decline")
		}
	}
}

func TestQuickRedirectAndDigest(t *testing.T) {
	for _, url := range []string{
		"https://release-assets.githubusercontent.com/static/path?q=1", "https://objects.githubusercontent.com/object",
		"http://release-assets.githubusercontent.com/", "https://release-assets.githubusercontent.com.evil.invalid/", "https://objects.githubusercontent.com:8080/",
		"https://user@objects.githubusercontent.com/", "https://unrelated.invalid/", "https://objects.githubusercontent.com/#fragment",
	} {
		req, err := http.NewRequest(http.MethodGet, url, nil)
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Referer", "fixture")
		ok := strings.HasSuffix(url, "?q=1") || strings.HasSuffix(url, "/object")
		if (quickRedirect(req, nil) == nil) != ok || ok && req.Referer() != "" {
			t.Error("unexpected redirect policy")
		}
		if quickRedirect(req, make([]*http.Request, 4)) == nil {
			t.Error("redirect loop accepted")
		}
	}
	digest := "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
	for _, contents := range []string{"abc", "ab", "abd", "abcX"} {
		if (checkQuickDigest(strings.NewReader(contents), 3, digest) == nil) != (contents == "abc") {
			t.Error("bad length or checksum policy")
		}
	}
}

func TestQuickChildIsolation(t *testing.T) {
	t.Setenv("TUNNEL_TOKEN", "fixture")
	t.Setenv("CLOUDFLARE_API_TOKEN", "fixture")
	t.Setenv("HTTPS_PROXY", "fixture")
	t.Setenv("OPENAI_API_KEY", "fixture")
	t.Setenv("HOME", "fixture")
	env := strings.Join(quickEnv("synthetic"), "\n")
	if strings.Contains(env, "fixture") || !strings.Contains(env, "USERPROFILE=synthetic") {
		t.Fatal("inherited unrelated credentials or home")
	}
}

func TestQuickParseAddress(t *testing.T) {
	found := make(chan string, 1)
	a := quickAnnouncement{found: found}
	for _, line := range []string{"https://trycloudflare.com", "https://sub.bad.trycloudflare.com", "http://bad.trycloudflare.com", "https://-bad.trycloudflare.com", "https://bad-.trycloudflare.com", "https://" + strings.Repeat("a", 64) + ".trycloudflare.com", "https://bad.trycloudflare.com:444", "https://bad.trycloudflare.com/hidden", "https://bad.trycloudflare.com.evil.invalid", "https://bad.trycloudflare.com@evil.invalid"} {
		a.Write([]byte(line + "\n"))
		if len(found) != 0 {
			t.Fatal("accepted invalid destination")
		}
	}
	a.Write([]byte(strings.Repeat("x", 2048)))
	if len(a.tail) > 256 {
		t.Fatal("excessive retained logs")
	}
	for _, ch := range " INF |  https://example-test-123.trycloudflare.com   |\r\n" {
		a.Write([]byte(string(ch)))
	}
	a.Write([]byte(" INF | https://other.trycloudflare.com |\n"))
	if len(found) != 1 || <-found != "wss://example-test-123.trycloudflare.com" || a.tail != "" {
		t.Fatal("split URL not parsed exactly once")
	}
}

func TestQuickRequiresCapturedAddressAndMatchingPID(t *testing.T) {
	dir := t.TempDir()
	file := filepath.Join(dir, "ready.pid")
	setPID := func(value string) {
		if err := os.WriteFile(file, []byte(value), 0600); err != nil {
			t.Fatal(err)
		}
	}
	found := make(chan string, 1)
	exit := make(chan struct{})
	setPID("321\n")
	wait := func(d time.Duration) (string, error) {
		ctx, cancel := context.WithTimeout(context.Background(), d)
		defer cancel()
		return awaitQuick(ctx, found, file, 321, exit)
	}
	if _, e := wait(205 * time.Millisecond); !errors.Is(e, context.DeadlineExceeded) {
		t.Fatal("announced without address")
	}
	const base = "wss://example-test-123.trycloudflare.com"
	found <- base
	setPID("123")
	if _, e := wait(205 * time.Millisecond); !errors.Is(e, context.DeadlineExceeded) {
		t.Fatal("ignored mismatched PID")
	}
	setPID("321")
	found <- base
	if v, e := wait(2 * time.Second); e != nil || v != base {
		t.Fatal("ready condition not recognized")
	}
	close(exit)
	if _, e := wait(2 * time.Second); e == nil || errors.Is(e, context.DeadlineExceeded) {
		t.Fatal("child exit ignored")
	}
}
