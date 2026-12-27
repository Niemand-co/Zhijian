package main

import (
	"bufio"
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"io"
	"net"
	"net/http"
	"net/textproto"
	"strings"
	"sync"
	"time"
)

// Only the protected entry point creates a gate. Its state lives for the
// lifetime of this listener. Neither QR nor MCP carries the iPad's key.
func startProtected(ctx context.Context, executable string, approve func(context.Context, string) bool) (Pairing, <-chan struct{}, error) {
	if approve == nil {
		return Pairing{}, nil, errors.New("公网连接需要在本机确认 iPad。")
	}
	return startDirectSession(ctx, executable, "127.0.0.1", 0, &deviceGate{approve: approve})
}

type deviceGate struct {
	token       string
	approve     func(context.Context, string) bool
	mu          sync.Mutex
	pending     bool
	approved    bool
	fingerprint [sha256.Size]byte
}

func (g *deviceGate) allow(ctx context.Context, fingerprint [sha256.Size]byte) bool {
	g.mu.Lock()
	if ctx.Err() != nil || g.approve == nil || g.pending {
		g.mu.Unlock()
		return false
	}
	if g.approved {
		match := subtle.ConstantTimeCompare(g.fingerprint[:], fingerprint[:]) == 1
		g.mu.Unlock()
		return match
	}
	g.pending = true
	g.mu.Unlock()
	deadline, cancel := context.WithTimeout(ctx, 35*time.Second)
	defer cancel()
	result := make(chan bool, 1)
	go func() {
		code := strings.ToUpper(hex.EncodeToString(fingerprint[:5]))
		accepted := g.approve(deadline, code)
		g.mu.Lock()
		// A delayed or abandoned prompt must never bind a device. Keep the
		// pending latch until the callback exits, even if the caller timed out.
		accepted = accepted && deadline.Err() == nil
		if accepted {
			g.approved = true
			g.fingerprint = fingerprint
		}
		g.pending = false
		g.mu.Unlock()
		result <- accepted
	}()
	select {
	case <-deadline.Done():
		return false
	case ok := <-result:
		return ok && deadline.Err() == nil
	}
}

const maxGateHeader = 8 << 10

// Parse one bounded, CRLF-delimited header block. Refuse folding, duplicate
// fields, framing, and pipelined data. Never forward the original client bytes.
func gateHeader(reader *bufio.Reader, request bool) []byte {
	var buf bytes.Buffer
	seen := make(map[string]bool)
	for i := 0; i < 64; i++ {
		line, err := reader.ReadSlice('\n')
		if err != nil || buf.Len()+len(line) > maxGateHeader || !bytes.HasSuffix(line, []byte("\r\n")) {
			return nil
		}
		buf.Write(line)
		line = line[:len(line)-2]
		if i == 0 {
			if request && string(line) != "GET / HTTP/1.1" {
				return nil
			}
			continue
		}
		if len(line) == 0 {
			if request && reader.Buffered() != 0 {
				return nil
			}
			return buf.Bytes()
		}
		name, _, ok := bytes.Cut(line, []byte(":"))
		if !ok || len(name) == 0 || line[0] == ' ' || line[0] == '\t' || bytes.ContainsAny(line, "\r\x00") {
			return nil
		}
		key := textproto.CanonicalMIMEHeaderKey(string(name))
		if seen[key] {
			return nil
		}
		seen[key] = true
		if request {
			switch key {
			case "Expect", "Transfer-Encoding", "Trailer", "Origin", "Proxy-Authorization", "Proxy-Connection", "Sec-Websocket-Protocol":
				return nil
			}
		}
	}
	return nil
}
func validUpgrade(h http.Header) bool {
	if !strings.EqualFold(h.Get("Upgrade"), "websocket") {
		return false
	}
	// URLSession may also advertise keep-alive. No arbitrary hop-by-hop fields.
	switch strings.ToLower(strings.TrimSpace(h.Get("Connection"))) {
	case "upgrade", "keep-alive, upgrade", "upgrade, keep-alive":
		return true
	}
	return false
}
func (g *deviceGate) request(ctx context.Context, client net.Conn) (string, bool) {
	if client.SetReadDeadline(time.Now().Add(5*time.Second)) != nil {
		return "", false
	}
	raw := gateHeader(bufio.NewReaderSize(client, maxGateHeader), true)
	if len(raw) == 0 || client.SetReadDeadline(time.Time{}) != nil {
		return "", false
	}
	r, err := http.ReadRequest(bufio.NewReader(bytes.NewReader(raw)))
	if err != nil {
		return "", false
	}
	defer r.Body.Close()
	h := r.Header
	if r.Host == "" || r.ContentLength != 0 || len(r.TransferEncoding) != 0 ||
		!validUpgrade(h) || h.Get("Sec-WebSocket-Version") != "13" || len(g.token) != 43 ||
		subtle.ConstantTimeCompare([]byte(h.Get("Authorization")), []byte("Bearer "+g.token)) != 1 {
		return "", false
	}
	key := h.Get("Sec-WebSocket-Key")
	challenge, err := base64.StdEncoding.Strict().DecodeString(key)
	if err != nil || len(challenge) != 16 || len(key) != 24 {
		return "", false
	}
	device := h.Get("X-Zhijian-Device")
	value, err := base64.RawURLEncoding.Strict().DecodeString(device)
	if err != nil || len(value) != 32 || len(device) != 43 ||
		subtle.ConstantTimeCompare([]byte(device), []byte(g.token)) == 1 {
		return "", false
	}
	if !g.allow(ctx, sha256.Sum256([]byte(device))) {
		return "", false
	}
	return key, true
}

// Rebuild a minimal upgrade request. The verified key and the original
// server-generated bearer are the only client-related values sent upstream.
// Never enable opaque forwarding until the local server has switched protocols.
func (g *deviceGate) upgrade(client, local net.Conn, key string) (io.Reader, error) {
	invalid := errors.New("本机 Codex 未完成连接。")
	deadline := time.Now().Add(5 * time.Second)
	if local.SetDeadline(deadline) != nil || client.SetWriteDeadline(deadline) != nil {
		return nil, invalid
	}
	request := "GET / HTTP/1.1\r\nHost: " + local.RemoteAddr().String() + "\r\n" +
		"Connection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Version: 13\r\n" +
		"Sec-WebSocket-Key: " + key + "\r\nAuthorization: Bearer " + g.token + "\r\n\r\n"
	if _, err := io.WriteString(local, request); err != nil {
		return nil, invalid
	}
	reader := bufio.NewReaderSize(local, maxGateHeader)
	raw := gateHeader(reader, false)
	if len(raw) == 0 {
		return nil, invalid
	}
	response, err := http.ReadResponse(bufio.NewReader(bytes.NewReader(raw)), nil)
	if err != nil {
		return nil, invalid
	}
	defer response.Body.Close()
	h := response.Header
	if response.StatusCode != http.StatusSwitchingProtocols || response.Proto != "HTTP/1.1" || !validUpgrade(h) ||
		h.Get("Sec-WebSocket-Protocol") != "" || h.Get("Sec-WebSocket-Extensions") != "" {
		return nil, invalid
	}
	accept := h.Get("Sec-WebSocket-Accept")
	digest, err := base64.StdEncoding.Strict().DecodeString(accept)
	if err != nil || len(digest) != 20 || len(accept) != 28 {
		return nil, invalid
	}
	// The iPad's WebSocket stack verifies Sec-WebSocket-Accept against its nonce.
	reply := "HTTP/1.1 101 Switching Protocols\r\nConnection: Upgrade\r\nUpgrade: websocket\r\nSec-WebSocket-Accept: " + accept + "\r\n\r\n"
	if _, err := io.WriteString(client, reply); err != nil {
		return nil, invalid
	}
	if local.SetDeadline(time.Time{}) != nil || client.SetWriteDeadline(time.Time{}) != nil {
		return nil, invalid
	}
	return reader, nil
}
