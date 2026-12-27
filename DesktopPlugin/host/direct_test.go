package main

import (
	"bufio"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/binary"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"os/exec"
	"slices"
	"strings"
	"testing"
	"time"
)

func TestDirectEndpointAndProcessEnv(t *testing.T) {
	for _, ip := range []string{"0.0.0.0", "::", "::ffff:10.0.0.1", "localhost", "127.0.0.1", "8.8.8.8", "172.32.0.1", "100.128.0.1"} {
		if validDirectEndpoint(ip, 8788) {
			t.Error("unexpected address", ip)
		}
	}
	for _, ip := range []string{"192.168.1.8", "10.0.1.8", "172.31.10.42", "100.64.0.1"} {
		if !validDirectEndpoint(ip, 8788) || validDirectEndpoint(ip, 0) {
			t.Error("port or network mismatch", ip)
		}
	}
	env := directEnv([]string{"CODEX_HOME=test", "OPENAI_API_KEY=fixture", "Codex_API_Key=fixture",
		"CANVAS_BIND=fixture", "CODEX_ACCESS_TOKEN=fixture", "PLUGIN_ROOT=fixture", "PATH=test"})
	if !slices.Equal(env, []string{"CODEX_HOME=test", "PATH=test"}) {
		t.Fatal("unexpected environment")
	}
	result := make(chan string, 1)
	a := directAnnouncement{result: result}
	for _, data := range []string{"listening on: ws://0.0.0.0:1\n", "  listeni", "ng on: ws://127.0.0.1:12", "34\r\n", "irrelevant"} {
		a.Write([]byte(data))
	}
	if len(result) != 1 || <-result != "127.0.0.1:1234" || len(a.tail) != 0 {
		t.Fatal("did not capture split port announcement")
	}
}

func TestDirectCertificate(t *testing.T) {
	expiry := time.Now().Add(directLifetime).Truncate(time.Second)
	config, pin, err := directCertificate("127.0.0.1", expiry)
	if err != nil {
		t.Fatal(err)
	}
	der := config.Certificates[0].Certificate[0]
	cert, err := x509.ParseCertificate(der)
	digest := sha256.Sum256(der)
	if err != nil || pin != hex.EncodeToString(digest[:]) || config.MinVersion < tls.VersionTLS12 ||
		!cert.NotAfter.Equal(expiry) || cert.VerifyHostname("127.0.0.1") != nil {
		t.Fatal("invalid certificate, expiry or pin")
	}
}

// Local smoke test only. No application profiles or external models are used.
func TestDirectIsolatedCodex(t *testing.T) {
	if testing.Short() || os.Getenv("TEST_REAL_CLI") != "1" {
		t.Skip("set TEST_REAL_CLI=1 to use the native executable on loopback")
	}
	exe, err := exec.LookPath("codex")
	if err != nil {
		t.Fatal("no test CLI")
	}
	base := t.TempDir()
	for _, k := range []string{"HOME", "CODEX_HOME", "USERPROFILE", "TMPDIR", "TMP", "TEMP", "XDG_CONFIG_HOME"} {
		t.Setenv(k, base)
	}
	t.Setenv("OPENAI_BASE_URL", "http://127.0.0.1:1/v1")
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	p, done, err := startDirect(ctx, exe, "127.0.0.1", 0)
	if err != nil {
		t.Fatal(err)
	}
	if p.Type != "zhijian-codex-v1" || p.Name == "" || len(p.Token) != 43 || len(p.Pin) != 64 ||
		!strings.HasPrefix(p.URL, "wss://127.0.0.1:") {
		t.Fatal("invalid pairing payload")
	}
	handshakeDirect(t, p, "invalid-fixture", 401)
	socket, reader := handshakeDirect(t, p, p.Token, 101)
	directTestSend(t, socket, `{"id":1,"method":"initialize","params":{"clientInfo":{"name":"zhijian_test","version":"1.0.0"},"capabilities":{"experimentalApi":true}}}`)
	directTestReply(t, reader, 1)
	directTestSend(t, socket, `{"method":"initialized"}`)
	directTestSend(t, socket, `{"id":2,"method":"project/list","params":{"limit":100}}`)
	list := directTestReply(t, reader, 2)
	var data []json.RawMessage
	if json.Unmarshal(list["data"], &data) != nil || len(data) != 0 {
		t.Fatal("expected an isolated empty project list")
	}
	incomplete, err := net.DialTimeout("tcp4", strings.TrimPrefix(p.URL, "wss://"), time.Second)
	if err != nil {
		t.Fatal(err)
	}
	defer incomplete.Close()
	cancel()
	select {
	case <-done:
	case <-time.After(5 * time.Second):
		t.Fatal("stop did not close all streams")
	}
	socket.SetReadDeadline(time.Now().Add(time.Second))
	_, err = io.Copy(io.Discard, reader)
	if timeout, ok := err.(net.Error); ok && timeout.Timeout() {
		t.Fatal("stream stayed open")
	}
	if c, err := net.DialTimeout("tcp4", strings.TrimPrefix(p.URL, "wss://"), time.Second); err == nil {
		c.Close()
		t.Fatal("listener stayed open")
	}
}

func handshakeDirect(t *testing.T, p Pairing, token string, status int) (net.Conn, *bufio.Reader) {
	t.Helper()
	conn, err := tls.DialWithDialer(&net.Dialer{Timeout: 4 * time.Second},
		"tcp4", strings.TrimPrefix(p.URL, "wss://"), &tls.Config{
			InsecureSkipVerify: true, // Only trust this test's exact self-signed leaf.
			VerifyConnection: func(s tls.ConnectionState) error {
				hash := sha256.Sum256(s.PeerCertificates[0].Raw)
				if p.Pin != hex.EncodeToString(hash[:]) {
					return errors.New("test pin mismatch")
				}
				return nil
			},
		})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { conn.Close() })
	conn.SetDeadline(time.Now().Add(6 * time.Second))
	var key [16]byte
	rand.Read(key[:])
	fmt.Fprintf(conn, "GET / HTTP/1.1\r\nHost: 192.168.10.42:8788\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\nSec-WebSocket-Key: %s\r\nAuthorization: Bearer %s\r\n\r\n", base64.StdEncoding.EncodeToString(key[:]), token)
	r := bufio.NewReader(conn)
	resp, err := http.ReadResponse(r, nil)
	if err != nil || resp.StatusCode != status {
		t.Fatalf("expected handshake status %d", status)
	}
	if status != 101 {
		resp.Body.Close()
		conn.Close()
	}
	return conn, r
}

func directTestSend(t *testing.T, w io.Writer, s string) {
	t.Helper()
	var mask [4]byte
	rand.Read(mask[:])
	b := []byte(s)
	h := []byte{0x81, 0x80 | byte(len(b))}
	if len(b) >= 126 {
		h = []byte{0x81, 0xfe, byte(len(b) >> 8), byte(len(b))}
	}
	for i := range b {
		b[i] ^= mask[i%4]
	}
	if _, err := w.Write(append(append(h, mask[:]...), b...)); err != nil {
		t.Fatal(err)
	}
}

func directTestReply(t *testing.T, r io.Reader, id int) map[string]json.RawMessage {
	t.Helper()
	for {
		var header [2]byte
		if _, err := io.ReadFull(r, header[:]); err != nil || header[0] != 0x81 || header[1] > 126 {
			t.Fatal("expected a text message")
		}
		size := uint16(header[1])
		if size == 126 {
			if err := binary.Read(r, binary.BigEndian, &size); err != nil {
				t.Fatal(err)
			}
		}
		b := make([]byte, size)
		if _, err := io.ReadFull(r, b); err != nil {
			t.Fatal(err)
		}
		var msg struct {
			ID     int
			Result map[string]json.RawMessage
		}
		if err := json.Unmarshal(b, &msg); err != nil {
			t.Fatal("invalid test reply")
		}
		if msg.ID == id {
			if msg.Result == nil {
				t.Fatal("test RPC failed")
			}
			return msg.Result
		}
	}
}
