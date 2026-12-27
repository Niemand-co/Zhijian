package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"io"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode"
)

// Pairing belongs only in the local QR window, never in MCP responses or logs.
type Pairing struct {
	Type      string `json:"type"`
	URL       string `json:"url"`
	Token     string `json:"token"`
	Pin       string `json:"pin"`
	Name      string `json:"name"`
	Admission string `json:"admission,omitempty"`
	RelayID   string `json:"relayID,omitempty"`
}

const directLifetime = 24 * time.Hour

func validDirectEndpoint(address string, port int) bool {
	if address == "127.0.0.1" {
		return port == 0 // Device-approved relay origin and isolated loopback tests.
	}
	ip, err := netip.ParseAddr(address)
	return err == nil && ip.Is4() && port == 8788 &&
		(ip.IsPrivate() || netip.MustParsePrefix("100.64.0.0/10").Contains(ip))
}

func directCertificate(address string, expires time.Time) (*tls.Config, string, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, "", err
	}
	leaf := &x509.Certificate{
		NotBefore: time.Now().Add(-5 * time.Minute), NotAfter: expires,
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IPAddresses: []net.IP{net.ParseIP(address)}, BasicConstraintsValid: true,
	}
	der, err := x509.CreateCertificate(rand.Reader, leaf, leaf, &key.PublicKey, key)
	if err != nil {
		return nil, "", err
	}
	pin := sha256.Sum256(der)
	return &tls.Config{
		MinVersion:   tls.VersionTLS12,
		Certificates: []tls.Certificate{{Certificate: [][]byte{der}, PrivateKey: key}},
	}, hex.EncodeToString(pin[:]), nil
}

func directName(fallback string) string {
	name, _ := os.Hostname()
	name = strings.TrimSpace(strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return -1
		}
		return r
	}, name))
	if name == "" {
		return fallback
	}
	runes := []rune(name)
	return string(runes[:min(40, len(runes))])
}

// Only the CLI reads its normal desktop sign-in. Don't pass project-specific
// key overrides or the parent plugin's environment controls to the service.
func directEnv(env []string) []string {
	var clean []string
	for _, item := range env {
		name, _, _ := strings.Cut(item, "=")
		key := strings.ToUpper(name)
		if strings.HasPrefix(key, "CANVAS_") || strings.HasPrefix(key, "PLUGIN_") ||
			key == "OPENAI_API_KEY" || key == "CODEX_API_KEY" || key == "CODEX_ACCESS_TOKEN" {
			continue
		}
		clean = append(clean, item)
	}
	return clean
}

// Read only the ephemeral loopback port from stderr, including split writes.
// All subsequent diagnostics are discarded, regardless of their contents.
type directAnnouncement struct {
	result chan string
	tail   string
}

var directListener = regexp.MustCompile(`listening on:\s*ws://127\.0\.0\.1:([0-9]{1,5})\s`)

func (a *directAnnouncement) Write(b []byte) (int, error) {
	if a.result != nil {
		a.tail += string(b)
		if match := directListener.FindStringSubmatch(a.tail); match != nil {
			if port, err := strconv.ParseUint(match[1], 10, 16); err == nil && port != 0 {
				a.result <- "127.0.0.1:" + match[1]
			}
			close(a.result)
			a.result, a.tail = nil, ""
		} else if len(a.tail) > 512 {
			a.tail = a.tail[len(a.tail)-512:]
		}
	}
	return len(b), nil
}

// Never expose a compatibility build which accepts unauthenticated upgrades.
func directAuthRequired(ctx context.Context, upstream string) bool {
	probe, cancel := context.WithTimeout(ctx, 4*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(probe, http.MethodGet, "http://"+upstream+"/", nil)
	if err != nil {
		return false
	}
	var key [16]byte
	rand.Read(key[:])
	req.Header.Set("Connection", "Upgrade")
	req.Header.Set("Upgrade", "websocket")
	req.Header.Set("Sec-WebSocket-Version", "13")
	req.Header.Set("Sec-WebSocket-Key", base64.StdEncoding.EncodeToString(key[:]))
	// A direct RoundTrip avoids both redirects and system HTTP proxies.
	tr := &http.Transport{DisableKeepAlives: true}
	resp, err := tr.RoundTrip(req)
	if err != nil {
		return false
	}
	defer resp.Body.Close()
	return resp.StatusCode == http.StatusUnauthorized
}

// startDirect owns exactly one dedicated App Server. Cancelling the context
// tears down every stream, the listener and this child before done closes.
func startDirect(ctx context.Context, executable, address string, port int) (Pairing, <-chan struct{}, error) {
	return startDirectSession(ctx, executable, address, port, nil)
}

func startDirectSession(ctx context.Context, executable, address string, port int, gate *deviceGate) (Pairing, <-chan struct{}, error) {
	if !validDirectEndpoint(address, port) {
		return Pairing{}, nil, errors.New("请选择本机的私网 IPv4 地址和端口 8788。")
	}
	if !filepath.IsAbs(executable) {
		return Pairing{}, nil, errors.New("未找到桌面版 Codex 程序。")
	}
	if err := ctx.Err(); err != nil {
		return Pairing{}, nil, err
	}
	expiry := time.Now().Add(directLifetime)
	config, pin, err := directCertificate(address, expiry)
	if err != nil {
		return Pairing{}, nil, errors.New("无法生成临时证书。")
	}
	var secret [32]byte
	rand.Read(secret[:])
	token := base64.RawURLEncoding.EncodeToString(secret[:])
	if gate != nil {
		gate.token = token
	}
	digest := sha256.Sum256([]byte(token))
	session, stop := context.WithDeadline(ctx, expiry)
	cmd := exec.CommandContext(session, executable, "app-server", "--listen", "ws://127.0.0.1:0",
		"--ws-auth", "capability-token", "--ws-token-sha256", hex.EncodeToString(digest[:]))
	cmd.Dir = os.TempDir()
	cmd.Env = directEnv(os.Environ())
	cmd.WaitDelay = 2 * time.Second
	announced := make(chan string, 1)
	cmd.Stderr = &directAnnouncement{result: announced}
	release, err := startDirectProcess(cmd)
	if err != nil {
		stop()
		return Pairing{}, nil, errors.New("无法启动独立的 Codex 服务，请确认桌面版可用并获准启动子进程。")
	}
	exited := make(chan struct{})
	go func() {
		_ = cmd.Wait()
		stop()
		release()
		close(exited)
	}()
	fail := func(reason string) (Pairing, <-chan struct{}, error) {
		stop()
		<-exited
		if err := ctx.Err(); err != nil {
			return Pairing{}, nil, err
		}
		return Pairing{}, nil, errors.New(reason)
	}
	var upstream string
	select {
	case upstream = <-announced:
	case <-session.Done():
	case <-time.After(15 * time.Second):
	}
	if upstream == "" {
		return fail("此版本未能启动带认证的 Codex App Server，请更新桌面端。")
	}
	if !directAuthRequired(session, upstream) {
		return fail("无法确认 Codex 的配对保护，未开放连接。")
	}
	lc := net.ListenConfig{}
	listener, err := lc.Listen(session, "tcp4", net.JoinHostPort(address, strconv.Itoa(port)))
	if err != nil {
		return fail("无法监听所选地址，请确认网络已连接且端口未被占用。")
	}
	if session.Err() != nil {
		listener.Close()
		return fail("Codex 已退出。")
	}
	done := make(chan struct{})
	go func() {
		unwatch := context.AfterFunc(session, func() { listener.Close() })
		var clients sync.WaitGroup
		slots := make(chan struct{}, 32)
		for {
			raw, err := listener.Accept()
			if err != nil {
				break
			}
			select {
			case slots <- struct{}{}:
				clients.Add(1)
				go func() {
					defer clients.Done()
					defer func() { <-slots }()
					directStream(session, raw, config, upstream, gate)
				}()
			default:
				raw.Close()
			}
		}
		stop()
		unwatch()
		listener.Close()
		clients.Wait()
		<-exited
		close(done)
	}()
	return Pairing{Type: "zhijian-codex-v1", URL: "wss://" + listener.Addr().String(),
		Pin: pin, Token: token, Name: directName(address)}, done, nil
}

// The CLI handles WebSocket authentication and all RPC messages. Only relay
// connections require an extra, locally approved device before dialing it.
func directStream(ctx context.Context, raw net.Conn, config *tls.Config, upstream string, gate *deviceGate) {
	defer raw.Close()
	client := tls.Server(raw, config)
	handshake, cancel := context.WithTimeout(ctx, 10*time.Second)
	err := client.HandshakeContext(handshake)
	cancel()
	if err != nil {
		return
	}
	var key string
	if gate != nil {
		interrupt := context.AfterFunc(ctx, func() { _ = raw.Close() })
		defer interrupt()
		var ok bool
		key, ok = gate.request(ctx, client)
		if !ok {
			return
		}
	}
	dialer := net.Dialer{Timeout: 4 * time.Second}
	local, err := dialer.DialContext(ctx, "tcp4", upstream)
	if err != nil {
		return
	}
	closePair := func() { raw.Close(); local.Close() }
	unwatch := context.AfterFunc(ctx, closePair)
	defer unwatch()
	defer closePair()
	var fromServer io.Reader = local
	if gate != nil {
		fromServer, err = gate.upgrade(client, local, key)
		if err != nil {
			return
		}
	}
	finished := make(chan struct{})
	go func() {
		io.Copy(local, client)
		closePair()
		close(finished)
	}()
	io.Copy(client, fromServer)
	closePair()
	<-finished
}
