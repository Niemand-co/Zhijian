// Test-only executable. Receives a synthetic home from the loopback fixture
// and returns its pairing only through an anonymous pipe to the test runner.
package main

import (
	"context"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"io"
	"net"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync/atomic"
	"syscall"
	"time"
)

func main() {
	home := os.Getenv("CODEX_HOME")
	if len(os.Args) != 2 || !filepath.IsAbs(os.Args[1]) || home == "" ||
		home != os.Getenv("HOME") || home != os.Getenv("TMPDIR") ||
		!strings.HasPrefix(filepath.Base(filepath.Dir(home)), "zhijian-direct-test-") ||
		!strings.HasPrefix(os.Getenv("OPENAI_BASE_URL"), "http://127.0.0.1:") {
		os.Exit(2)
	}
	// The Codex subprocess must never inherit the fixture's response pipe.
	syscall.CloseOnExec(3)
	ctx, cancel := context.WithTimeout(context.Background(), 110*time.Second)
	defer cancel()
	relay := os.Getenv("ZH_RELAY_TEST") == "1"
	var pairing Pairing
	var done, relayDone <-chan struct{}
	var err error
	var approvals atomic.Int32
	if relay {
		// Only local fixtures may simulate the Windows user's decision. A second
		// prompt counts as a failure even if the calling client is rejected.
		format := regexp.MustCompile("^[A-F0-9]{10}$")
		pairing, done, err = startProtected(ctx, os.Args[1], func(ctx context.Context, code string) bool {
			approvals.Add(1)
			return ctx.Err() == nil && format.MatchString(code)
		})
	} else {
		pairing, done, err = startDirect(ctx, os.Args[1], "127.0.0.1", 0)
	}
	if err != nil {
		os.Exit(3)
	}
	endpoints := []string{strings.TrimPrefix(pairing.URL, "wss://")}
	if relay {
		// No cloudflared process. The test client's outer WS leg reaches
		// the Go origin directly. Desktop TLS stays enabled end-to-end.
		var origin string
		origin, pairing.Admission, relayDone, err = startRelayOrigin(ctx, pairing)
		if err != nil || !strings.HasPrefix(origin, "http://127.0.0.1:") {
			cancel()
			<-done
			os.Exit(6)
		}
		addr := strings.TrimPrefix(origin, "http://")
		endpoints = append(endpoints, addr)
		var nonce [16]byte
		rand.Read(nonce[:])
		pairing.RelayID = base64.RawURLEncoding.EncodeToString(nonce[:])
		pairing.URL = "wss://" + addr
		pairing.Type = "zhijian-relay-v1"
	}
	pipe := os.NewFile(3, "pairing")
	if err := json.NewEncoder(pipe).Encode(pairing); err != nil {
		cancel()
		<-done
		os.Exit(4)
	}
	pipe.Close()
	go func() {
		_, _ = io.Copy(io.Discard, os.Stdin)
		cancel()
	}()
	<-done
	cancel()
	if relay {
		<-relayDone
		if approvals.Load() != 1 {
			os.Exit(7)
		}
	}
	for _, addr := range endpoints {
		if conn, err := net.DialTimeout("tcp4", addr, time.Second); err == nil {
			conn.Close()
			os.Exit(5)
		}
	}
}
