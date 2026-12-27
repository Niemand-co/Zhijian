package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func gateFixture(seed byte) string {
	return base64.RawURLEncoding.EncodeToString(bytes.Repeat([]byte{seed}, 32))
}
func fixtureHandshake(device string) string {
	return "GET / HTTP/1.1\r\nHost: 127.0.0.1:55001\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n" +
		"Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==\r\nSec-WebSocket-Version: 13\r\n" +
		"Sec-WebSocket-Extensions: permessage-deflate; client_max_window_bits\r\n" +
		"Authorization: Bearer " + gateFixture(1) + "\r\nX-Zhijian-Device: " + device + "\r\n\r\n"
}
func askGate(ctx context.Context, g *deviceGate, request string) bool {
	a, b := net.Pipe()
	defer a.Close()
	defer b.Close()
	go io.WriteString(b, request)
	_, ok := g.request(ctx, a)
	return ok
}
func TestGateInvalidRequestsNeverPrompt(t *testing.T) {
	ctx := context.Background()
	if _, _, err := startProtected(ctx, "", nil); err == nil {
		t.Fatal("missing device approval")
	}
	var calls atomic.Int32
	g := &deviceGate{token: gateFixture(1), approve: func(context.Context, string) bool { calls.Add(1); return true }}
	valid := fixtureHandshake(gateFixture(2))
	for _, bad := range []string{
		strings.Replace(valid, "Bearer "+gateFixture(1), "Bearer "+gateFixture(3), 1),
		strings.Replace(valid, "X-Zhijian-Device: "+gateFixture(2)+"\r\n", "", 1),
		fixtureHandshake(gateFixture(1)), fixtureHandshake(""), fixtureHandshake(gateFixture(2) + "="), fixtureHandshake(strings.Repeat("!", 43)),
		strings.Replace(valid, "GET / ", "GET /x ", 1), strings.Replace(valid, "GET / ", "POST / ", 1),
		strings.Replace(valid, "Version: 13", "Version: 12", 1),
		strings.Replace(valid, "dGhlIHNhbXBsZSBub25jZQ==", "short", 1),
		strings.Replace(valid, "Upgrade: websocket", "Upgrade: other", 1),
		strings.Replace(valid, "Connection: Upgrade", "Connection: close", 1),
		strings.Replace(valid, "\r\n", "\n", 1), valid + valid,
	} {
		if askGate(ctx, g, bad) {
			t.Fatal("invalid handshake accepted")
		}
	}
	for _, extra := range []string{
		"Authorization: Bearer " + gateFixture(1), "x-zhijian-device: " + gateFixture(3),
		"Content-Length: 1", "Transfer-Encoding: chunked", "Expect: 100-continue", "Origin: https://example.org",
		" Proxy-Authorization: invalid", "Sec-WebSocket-Protocol: unexpected", "X-Too-Long: " + strings.Repeat("t", 8192),
	} {
		if askGate(ctx, g, strings.Replace(valid, "\r\n\r\n", "\r\n"+extra+"\r\n\r\n", 1)) {
			t.Fatal("unexpected extra header allowed")
		}
	}
	if calls.Load() != 0 {
		t.Fatal("malformed request triggered an approval")
	}
}

func TestGateOneDeviceAndOnePending(t *testing.T) {
	ctx := context.Background()
	entered := make(chan string, 1)
	release := make(chan struct{})
	var calls atomic.Int32
	g := &deviceGate{token: gateFixture(1), approve: func(ctx context.Context, code string) bool {
		calls.Add(1)
		entered <- code
		<-release
		return true
	}}
	first, other := fixtureHandshake(gateFixture(2)), fixtureHandshake(gateFixture(3))
	result := make(chan bool, 1)
	go func() { result <- askGate(ctx, g, first) }()
	var code string
	select {
	case code = <-entered:
	case <-time.After(time.Second):
		t.Fatal("valid request did not prompt")
	}
	hash := sha256.Sum256([]byte(gateFixture(2)))
	if code != fmt.Sprintf("%X", hash[:5]) {
		t.Fatal("verification code mismatch")
	}
	if askGate(ctx, g, other) || askGate(ctx, g, first) {
		t.Fatal("second device or duplicate admitted while pending")
	}
	close(release)
	if !<-result || !askGate(ctx, g, first) || askGate(ctx, g, other) || calls.Load() != 1 {
		t.Fatal("device binding or prompt count mismatch")
	}
}
func TestGateCancellationAndRejection(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	g := &deviceGate{token: gateFixture(1), approve: func(ctx context.Context, _ string) bool {
		cancel()
		<-ctx.Done()
		return true
	}}
	if askGate(ctx, g, fixtureHandshake(gateFixture(2))) {
		t.Fatal("approval returned after cancellation")
	}
	deadline := time.Now().Add(time.Second)
	for {
		g.mu.Lock()
		pending, approved := g.pending, g.approved
		g.mu.Unlock()
		if approved {
			t.Fatal("late response bound a device")
		}
		if !pending {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("approval did not finish")
		}
		time.Sleep(time.Millisecond)
	}
	g.approve = func(context.Context, string) bool { return false }
	if askGate(context.Background(), g, fixtureHandshake(gateFixture(2))) {
		t.Fatal("denied device was admitted")
	}
	g.approve = func(context.Context, string) bool { return true }
	if !askGate(context.Background(), g, fixtureHandshake(gateFixture(3))) {
		t.Fatal("rejection incorrectly bound a device")
	}
}

func TestGateBeforeUpstreamAndRebuiltRequest(t *testing.T) {
	// A loopback test double stands in for Codex. No executable, user profile
	// or external endpoint is accessed. The device's TLS handshake uses net.Pipe.
	ctx, cancel := context.WithTimeout(context.Background(), 6*time.Second)
	defer cancel()
	listener, err := net.ListenTCP("tcp4", &net.TCPAddr{IP: net.IPv4(127, 0, 0, 1)})
	if err != nil {
		t.Fatal(err)
	}
	defer listener.Close()
	config, _, err := directCertificate("127.0.0.1", time.Now().Add(time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	cert, err := x509.ParseCertificate(config.Certificates[0].Certificate[0])
	if err != nil {
		t.Fatal(err)
	}
	roots := x509.NewCertPool()
	roots.AddCert(cert)
	var accepted atomic.Bool
	g := &deviceGate{token: gateFixture(1), approve: func(context.Context, string) bool { return accepted.Load() }}
	dial := func(device string) (net.Conn, chan struct{}) {
		a, b := net.Pipe()
		done := make(chan struct{})
		go func() { defer close(done); directStream(ctx, b, config, listener.Addr().String(), g) }()
		c := tls.Client(a, &tls.Config{ServerName: "127.0.0.1", RootCAs: roots})
		c.SetDeadline(time.Now().Add(2 * time.Second))
		t.Cleanup(func() { a.Close() })
		if _, err := io.WriteString(c, fixtureHandshake(device)); err != nil {
			t.Fatal(err)
		}
		return c, done
	}
	for _, device := range []string{"", gateFixture(2)} {
		_, done := dial(device)
		select {
		case <-done:
		case <-ctx.Done():
			t.Fatal("rejected connection remained open")
		}
	}
	listener.SetDeadline(time.Now().Add(80 * time.Millisecond))
	if c, e := listener.Accept(); e == nil {
		c.Close()
		t.Fatal("unapproved device reached upstream")
	}
	accepted.Store(true)
	client, done := dial(gateFixture(2))
	listener.SetDeadline(time.Now().Add(2 * time.Second))
	upstream, err := listener.Accept()
	if err != nil {
		t.Fatal(err)
	}
	defer upstream.Close()
	upstream.SetDeadline(time.Now().Add(2 * time.Second))
	req, err := http.ReadRequest(bufio.NewReader(upstream))
	if err != nil {
		t.Fatal(err)
	}
	if req.Header.Get("X-Zhijian-Device") != "" || req.Header.Get("Sec-WebSocket-Extensions") != "" ||
		req.Header.Get("Authorization") != "Bearer "+gateFixture(1) || req.Host != listener.Addr().String() || len(req.Header) != 5 {
		t.Fatal("upstream request not rebuilt")
	}
	go io.WriteString(upstream, "HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: s3pPLMBiTxaQ9kYGzzhZRbK+xOo=\r\n\r\nready")
	buffered := bufio.NewReader(client)
	response, err := http.ReadResponse(buffered, nil)
	if err != nil || response.StatusCode != 101 {
		t.Fatal("failed to send upstream switching response")
	}
	var msg [5]byte
	if _, err := io.ReadFull(buffered, msg[:]); err != nil || string(msg[:]) != "ready" {
		t.Fatal("early server bytes lost")
	}
	cancel()
	select {
	case <-done:
	case <-time.After(time.Second):
		t.Fatal("cancellation did not close stream")
	}
}
