package main

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/base64"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"strings"
	"sync"
	"time"

	"github.com/coder/websocket"
)

const (
	relayPath     = "/v1/bridge"
	relayFrame    = 32 << 10
	relaySessions = 12
)

// The sole TCP destination is the dedicated loopback TLS endpoint returned by
// startDirect. Never take a destination, path, or headers from the remote peer.
func relayDestination(pair Pairing) (string, error) {
	address, err := netip.ParseAddrPort(strings.TrimPrefix(pair.URL, "wss://"))
	if err != nil || pair.Type != "zhijian-codex-v1" || pair.URL != "wss://"+address.String() ||
		address.Addr() != netip.MustParseAddr("127.0.0.1") || address.Port() < 1024 {
		return "", errors.New("公网连接需要本次启动的本机加密服务。")
	}
	return address.String(), nil
}

// startRelayOrigin gives cloudflared a loopback HTTP origin, without a path.
// The public WSS client appends relayPath and presents a distinct, disposable
// admission code. The Codex bearer and its TLS session stay inside the frames.
func startRelayOrigin(ctx context.Context, pair Pairing) (localURL string, admission string, done <-chan struct{}, err error) {
	target, err := relayDestination(pair)
	if err != nil {
		return "", "", nil, err
	}
	if err := ctx.Err(); err != nil {
		return "", "", nil, err
	}
	var nonce [32]byte
	rand.Read(nonce[:])
	admission = base64.RawURLEncoding.EncodeToString(nonce[:])
	listener, err := net.Listen("tcp4", "127.0.0.1:0")
	if err != nil {
		return "", "", nil, errors.New("无法建立本机中继入口。")
	}
	session, cancel := context.WithCancel(ctx)
	origin := &relayOrigin{ctx: session, auth: []byte("Bearer " + admission), target: target, slots: make(chan struct{}, relaySessions)}
	srv := &http.Server{
		Handler:           origin,
		ReadHeaderTimeout: 5 * time.Second,
		WriteTimeout:      10 * time.Second,
		IdleTimeout:       10 * time.Second,
		MaxHeaderBytes:    8192,
		ErrorLog:          log.New(io.Discard, "", 0),
	}
	bounded := &relayListener{Listener: listener, slots: make(chan struct{}, 32)}
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		unwatch := context.AfterFunc(session, func() { _ = srv.Close() })
		_ = srv.Serve(bounded)
		cancel()
		unwatch()
		_ = srv.Close()
		// After Serve exits there are no further Accept calls. HTTP Close alone
		// does not wait for upgraded connections, so account for them explicitly.
		bounded.connections.Wait()
		origin.mu.Lock()
		origin.closed = true
		origin.mu.Unlock()
		origin.handlers.Wait()
	}()
	return "http://" + listener.Addr().String(), admission, stopped, nil
}

type relayListener struct {
	net.Listener
	slots       chan struct{}
	connections sync.WaitGroup
}

type relayConn struct {
	net.Conn
	release func()
}

func (c *relayConn) Close() error {
	err := c.Conn.Close()
	c.release()
	return err
}

func (l *relayListener) Accept() (net.Conn, error) {
	for {
		c, err := l.Listener.Accept()
		if err != nil {
			return nil, err
		}
		select {
		case l.slots <- struct{}{}:
			l.connections.Add(1)
			return &relayConn{Conn: c, release: sync.OnceFunc(func() { <-l.slots; l.connections.Done() })}, nil
		default:
			_ = c.Close()
		}
	}
}

type relayOrigin struct {
	ctx      context.Context
	target   string
	auth     []byte
	slots    chan struct{}
	mu       sync.Mutex
	window   time.Time
	requests int
	closed   bool
	handlers sync.WaitGroup
}

func (o *relayOrigin) permit(now time.Time) bool {
	o.mu.Lock()
	defer o.mu.Unlock()
	if now.Sub(o.window) >= time.Second {
		o.window = now
		o.requests = 0
	}
	if o.closed || o.requests >= 48 {
		return false
	}
	o.requests++
	o.handlers.Add(1)
	return true
}

func (o *relayOrigin) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	if !o.permit(time.Now()) {
		w.WriteHeader(http.StatusTooManyRequests)
		return
	}
	defer o.handlers.Done()
	// The origin is local HTTP. Reject explicitly insecure edge requests and
	// browsers, which set Origin on WebSocket upgrades. Do not echo input.
	proto := r.Header.Values("X-Forwarded-Proto")
	if r.Method != http.MethodGet || r.RequestURI != relayPath || r.ContentLength != 0 || len(r.TransferEncoding) != 0 ||
		len(r.Header.Values("Origin")) != 0 || len(r.Header.Values("Sec-WebSocket-Protocol")) != 0 ||
		len(proto) > 1 || (len(proto) == 1 && proto[0] != "https" && proto[0] != "wss") {
		w.WriteHeader(http.StatusNotFound)
		return
	}
	auth := r.Header.Values("Authorization")
	if len(auth) != 1 || subtle.ConstantTimeCompare([]byte(auth[0]), o.auth) != 1 {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	if !strings.EqualFold(r.Header.Get("Upgrade"), "websocket") {
		w.WriteHeader(http.StatusUpgradeRequired)
		return
	}
	select {
	case o.slots <- struct{}{}:
		defer func() { <-o.slots }()
	default:
		w.WriteHeader(http.StatusTooManyRequests)
		return
	}
	// Only use the server lifetime after hijacking. The request context may
	// be cancelled independently by net/http as it hands off the connection.
	ws, err := websocket.Accept(w, r, &websocket.AcceptOptions{CompressionMode: websocket.CompressionDisabled})
	if err != nil {
		return
	}
	ws.SetReadLimit(relayFrame)
	defer ws.CloseNow()
	dialer := net.Dialer{Timeout: 3 * time.Second}
	tcp, err := dialer.DialContext(o.ctx, "tcp4", o.target)
	if err != nil {
		return
	}
	o.bridge(ws, tcp)
}

func (o *relayOrigin) bridge(ws *websocket.Conn, tcp net.Conn) {
	ctx, cancel := context.WithCancel(o.ctx)
	var jobs sync.WaitGroup
	run := func(f func()) {
		jobs.Add(1)
		go func() { defer jobs.Done(); defer cancel(); f() }()
	}
	// No unbounded queues. Propagate backpressure directly in both directions.
	run(func() {
		for {
			kind, payload, err := ws.Read(ctx)
			if err != nil || kind != websocket.MessageBinary || len(payload) == 0 {
				return
			}
			if tcp.SetWriteDeadline(time.Now().Add(25*time.Second)) != nil {
				return
			}
			if _, err := tcp.Write(payload); err != nil {
				return
			}
		}
	})
	run(func() {
		var buf [relayFrame]byte
		for {
			n, err := tcp.Read(buf[:])
			if n > 0 {
				deadline, finish := context.WithTimeout(ctx, 25*time.Second)
				sendErr := ws.Write(deadline, websocket.MessageBinary, buf[:n])
				finish()
				if sendErr != nil {
					return
				}
			}
			if err != nil {
				return
			}
		}
	})
	run(func() {
		ticker := time.NewTicker(25 * time.Second)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
				deadline, finish := context.WithTimeout(ctx, 10*time.Second)
				err := ws.Ping(deadline)
				finish()
				if err != nil {
					return
				}
			}
		}
	})
	<-ctx.Done()
	_ = tcp.Close()
	_ = ws.CloseNow()
	jobs.Wait()
}
