package main

import (
	"bytes"
	"context"
	"crypto/tls"
	"crypto/x509"
	"io"
	"net"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/coder/websocket"
)

func TestRelayRejectsUnexpectedDestinations(t *testing.T) {
	for _, url := range []string{"wss://example.org:8788", "ws://127.0.0.1:39876", "wss://127.0.0.1:443", "wss://127.0.0.1:12345/x", "wss://127.0.0.1:12345?target=abc", "wss://127.0.0.1:12345#x", "wss://127.0.0.2:34567", "wss://[::1]:23456", "wss://127.0.0.1:23456@localhost:56789"} {
		if _, err := relayDestination(Pairing{Type: "zhijian-codex-v1", URL: url}); err == nil {
			t.Errorf("unexpected target %q", url)
		}
	}
	if _, err := relayDestination(Pairing{Type: "other", URL: "wss://127.0.0.1:23456"}); err == nil {
		t.Error("unexpected endpoint type")
	}
}

type relayFixture struct {
	ctx         context.Context
	cancel      context.CancelFunc
	local, code string
	upstream    net.Listener
	done        <-chan struct{}
}

func startRelayFixture(t *testing.T) *relayFixture {
	t.Helper()
	upstream, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { upstream.Close() })
	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	t.Cleanup(cancel)
	pair := Pairing{Type: "zhijian-codex-v1", URL: "wss://" + upstream.Addr().String(), Token: strings.Repeat("i", 43)}
	local, code, done, err := startRelayOrigin(ctx, pair)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		cancel()
		select {
		case <-done:
		case <-time.After(3 * time.Second):
			t.Error("bridge failed to drain")
		}
	})
	if !strings.HasPrefix(local, "http://127.0.0.1:") || len(code) != 43 || code == pair.Token {
		t.Fatal("invalid origin or admission")
	}
	return &relayFixture{ctx, cancel, local, code, upstream, done}
}
func (f *relayFixture) dial(t *testing.T, path string, headers http.Header, status int) *websocket.Conn {
	t.Helper()
	tr := &http.Transport{DisableKeepAlives: true}
	t.Cleanup(tr.CloseIdleConnections)
	ws, resp, err := websocket.Dial(f.ctx, "ws"+strings.TrimPrefix(f.local, "http")+path, &websocket.DialOptions{
		HTTPClient: &http.Client{Transport: tr}, HTTPHeader: headers})
	if status != 101 {
		if err == nil || resp == nil || resp.StatusCode != status {
			t.Fatalf("expected HTTP %d", status)
		}
		return nil
	}
	if err != nil {
		t.Fatal("expected a valid local upgrade")
	}
	t.Cleanup(func() { ws.CloseNow() })
	return ws
}
func (f *relayFixture) headers() http.Header {
	return http.Header{"Authorization": {"Bearer " + f.code}, "X-Forwarded-Proto": {"https"}}
}

func TestRelayAdmission(t *testing.T) {
	f := startRelayFixture(t)
	for _, path := range []string{"/", "/v1/bridge?", "/v1/bridge?host=localhost", "/v1/%62ridge", "//v1/bridge"} {
		f.dial(t, path, f.headers(), 404)
	}
	f.dial(t, relayPath, nil, 401)
	for _, tc := range []struct {
		name, value string
		status      int
	}{
		{"Origin", "https://example.org", 404}, {"X-Forwarded-Proto", "http", 404}, {"Sec-WebSocket-Protocol", "alternate", 404}, {"Authorization", "Bearer " + strings.Repeat("i", 43), 401},
	} {
		h := f.headers()
		h.Set(tc.name, tc.value)
		f.dial(t, relayPath, h, tc.status)
	}
	h := f.headers()
	h.Add("Authorization", "Bearer duplicate")
	f.dial(t, relayPath, h, 401)
	req, _ := http.NewRequestWithContext(f.ctx, http.MethodGet, f.local+relayPath, nil)
	req.Header = f.headers()
	tr := &http.Transport{DisableKeepAlives: true}
	res, err := tr.RoundTrip(req)
	if err != nil {
		t.Fatal(err)
	}
	res.Body.Close()
	if res.StatusCode != 426 {
		t.Fatal("accepted plain HTTP")
	}
	listener := f.upstream.(*net.TCPListener)
	_ = listener.SetDeadline(time.Now().Add(80 * time.Millisecond))
	if c, err := listener.Accept(); err == nil {
		c.Close()
		t.Fatal("invalid upgrade reached upstream")
	}
}

func TestRelayNestedTLSAndCancellation(t *testing.T) {
	f := startRelayFixture(t)
	config, _, err := directCertificate("127.0.0.1", time.Now().Add(time.Hour))
	if err != nil {
		t.Fatal(err)
	}
	leaf, err := x509.ParseCertificate(config.Certificates[0].Certificate[0])
	if err != nil {
		t.Fatal(err)
	}
	roots := x509.NewCertPool()
	roots.AddCert(leaf)
	ws := f.dial(t, relayPath, f.headers(), 101)
	end := make(chan error, 1)
	go func() {
		c, err := f.upstream.Accept()
		if err != nil {
			end <- err
			return
		}
		defer c.Close()
		s := tls.Server(c, config)
		_, err = io.Copy(s, s)
		end <- err
	}()
	conn := websocket.NetConn(f.ctx, ws, websocket.MessageBinary)
	inner := tls.Client(conn, &tls.Config{ServerName: "127.0.0.1", RootCAs: roots, MinVersion: tls.VersionTLS12})
	defer inner.Close()
	// First bytes at the origin must be the actual TLS ClientHello. Forwarding
	// HTTP headers or terminating TLS at the bridge breaks this handshake.
	if err := inner.HandshakeContext(f.ctx); err != nil {
		t.Fatal(err)
	}
	data := bytes.Repeat([]byte("fixture: encrypted binary chunk\x00"), 13000)
	written := make(chan error, 1)
	go func() { _, err := inner.Write(data); written <- err }()
	echoed := make([]byte, len(data))
	if _, err := io.ReadFull(inner, echoed); err != nil || !bytes.Equal(data, echoed) {
		t.Fatal("nested TLS round trip failed", err)
	}
	if err := <-written; err != nil {
		t.Fatal(err)
	}
	half, err := net.DialTimeout("tcp4", strings.TrimPrefix(f.local, "http://"), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer half.Close()
	f.cancel()
	select {
	case <-f.done:
	case <-time.After(2 * time.Second):
		t.Fatal("connections did not drain")
	}
	select {
	case <-end:
	case <-time.After(time.Second):
		t.Fatal("upstream still open")
	}
	if c, err := net.DialTimeout("tcp4", strings.TrimPrefix(f.local, "http://"), time.Second); err == nil {
		c.Close()
		t.Fatal("origin remained open")
	}
}

func TestRelayMessageLimits(t *testing.T) {
	f := startRelayFixture(t)
	for _, tc := range []struct {
		kind websocket.MessageType
		size int
	}{
		{websocket.MessageText, 16}, {websocket.MessageBinary, relayFrame + 1}, {websocket.MessageBinary, 0},
	} {
		ws := f.dial(t, relayPath, f.headers(), 101)
		c, err := f.upstream.Accept()
		if err != nil {
			t.Fatal(err)
		}
		c.SetReadDeadline(time.Now().Add(2 * time.Second))
		if err := ws.Write(f.ctx, tc.kind, make([]byte, tc.size)); err != nil {
			t.Fatal(err)
		}
		_, _, readErr := ws.Read(f.ctx)
		if readErr == nil || f.ctx.Err() != nil {
			t.Fatal("invalid frame did not immediately close the connection")
		}
		var b [1]byte
		if n, err := c.Read(b[:]); n > 0 || err != io.EOF {
			t.Fatalf("invalid frame leaked data or failed to close upstream: %d %v", n, err)
		}
		c.Close()
	}
}

func TestRelayConnectionLimit(t *testing.T) {
	f := startRelayFixture(t)
	for i := 0; i < relaySessions; i++ {
		f.dial(t, relayPath, f.headers(), 101)
		c, err := f.upstream.Accept()
		if err != nil {
			t.Fatal(err)
		}
		defer c.Close()
	}
	f.dial(t, relayPath, f.headers(), 429)
}
