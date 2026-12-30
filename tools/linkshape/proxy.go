package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log"
	"math/rand/v2"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"sync"
	"sync/atomic"
	"time"
)

// Proxy is an HTTP-aware proxy: it reads each request on a connection (so
// per-path rules hold on kept-alive connections), decides its Mode from the
// method and path only, and otherwise passes bytes through unbuffered.
type Proxy struct {
	cfg  atomic.Pointer[Config]
	rp   *httputil.ReverseProxy
	logf *log.Logger
	done chan struct{}

	mu   sync.Mutex
	held map[net.Conn]struct{}
}

// NewProxy builds a proxy to target (host:port) with an initial config.
// logf receives one line per request carrying the method and path, never
// headers or the query.
func NewProxy(target string, cfg *Config, logf *log.Logger) *Proxy {
	p := &Proxy{logf: logf, done: make(chan struct{}), held: map[net.Conn]struct{}{}}
	p.cfg.Store(cfg)
	u := &url.URL{Scheme: "http", Host: target}
	p.rp = &httputil.ReverseProxy{
		Rewrite: func(pr *httputil.ProxyRequest) {
			pr.SetURL(u)
			pr.Out.Host = pr.In.Host // as transparent as a router
		},
		FlushInterval: -1, // Beacon (SSE), HLS segments and ranges stream through
		Transport: &http.Transport{
			Proxy:              nil,
			DisableCompression: true,
			MaxIdleConns:       32,
			IdleConnTimeout:    60 * time.Second,
		},
		ErrorLog: log.New(io.Discard, "", 0),
		ErrorHandler: func(w http.ResponseWriter, r *http.Request, _ error) {
			p.logf.Printf("%s %s upstream error", r.Method, r.URL.Path)
			w.WriteHeader(http.StatusBadGateway)
		},
	}
	return p
}

// Config returns the rules in force.
func (p *Proxy) Config() *Config { return p.cfg.Load() }

// SetConfig replaces the rules for every request from now on.
func (p *Proxy) SetConfig(c *Config) { p.cfg.Store(c) }

// Serve accepts on ln until Close. While the default mode is hang and there
// are no rules, new connections are accepted and held open, unread and
// unanswered. With rules, requests are read and hang unless a rule matches.
func (p *Proxy) Serve(ln net.Listener) error {
	srv := &http.Server{Handler: p, ErrorLog: log.New(io.Discard, "", 0)}
	go func() { <-p.done; _ = srv.Close() }()
	err := srv.Serve(&gate{Listener: ln, p: p})
	if errors.Is(err, http.ErrServerClosed) {
		return nil
	}
	return err
}

// Close stops serving and releases every held and in-flight connection.
func (p *Proxy) Close() {
	select {
	case <-p.done:
		return
	default:
		close(p.done)
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	for c := range p.held {
		_ = c.Close()
	}
}

type gate struct {
	net.Listener
	p *Proxy
}

func (g *gate) Accept() (net.Conn, error) {
	for {
		c, err := g.Listener.Accept()
		if err != nil {
			return nil, err
		}
		// With rules in force the request must be read so first-match-wins
		// holds; ServeHTTP hangs whatever no rule matches.
		if cfg := g.p.cfg.Load(); !cfg.Default.Hang || len(cfg.Rules) > 0 {
			return c, nil
		}
		g.p.hold(c)
	}
}

// hold keeps c open without ever answering. It reads and discards only so the
// connection is released when the client gives up.
func (p *Proxy) hold(c net.Conn) {
	p.mu.Lock()
	p.held[c] = struct{}{}
	p.mu.Unlock()
	go func() {
		_, _ = io.Copy(io.Discard, c)
		_ = c.Close()
		p.mu.Lock()
		delete(p.held, c)
		p.mu.Unlock()
	}()
}

func (p *Proxy) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	m := p.cfg.Load().Pick(r.Method, r.URL.Path)
	p.logf.Printf("%s %s", r.Method, r.URL.Path)

	if m.Delay > 0 && !p.sleep(r.Context(), m.Delay) {
		return
	}
	if m.Hang {
		_, _ = io.Copy(io.Discard, r.Body) // lets the server notice a client that gives up
		select {                           // answer nothing until the client or the proxy gives up
		case <-r.Context().Done():
		case <-p.done:
		}
		return
	}
	if m.Status != 0 {
		w.Header().Set("Content-Length", "0")
		w.WriteHeader(m.Status)
		return
	}
	dropAfter := -1
	if m.DropAfter >= 0 && (m.DropPct == 0 || rand.IntN(100) < m.DropPct) {
		dropAfter = m.DropAfter
	}
	if m.limiter != nil || dropAfter >= 0 {
		w = &shapedWriter{ResponseWriter: w, lim: m.limiter, dropAfter: dropAfter}
	}
	p.rp.ServeHTTP(w, r)
}

func (p *Proxy) sleep(ctx context.Context, d time.Duration) bool {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-t.C:
		return true
	case <-ctx.Done():
		return false
	case <-p.done:
		return false
	}
}

// shapedWriter paces the response body and cuts the connection after
// dropAfter bytes. It stays a Flusher and unwraps for ResponseController, so
// streaming and upgrades behave as without it.
type shapedWriter struct {
	http.ResponseWriter
	lim       *limiter
	dropAfter int // -1 = never
	written   int
}

const paceChunk = 2048

func (s *shapedWriter) Unwrap() http.ResponseWriter { return s.ResponseWriter }

func (s *shapedWriter) Flush() { _ = http.NewResponseController(s.ResponseWriter).Flush() }

func (s *shapedWriter) WriteHeader(code int) {
	if s.dropAfter == 0 && code >= 200 {
		panic(http.ErrAbortHandler) // closes the connection with no response
	}
	s.ResponseWriter.WriteHeader(code)
}

func (s *shapedWriter) Write(b []byte) (int, error) {
	total := 0
	for len(b) > 0 {
		n := min(len(b), paceChunk)
		if s.dropAfter >= 0 {
			n = min(n, s.dropAfter-s.written)
		}
		if n > 0 {
			if s.lim != nil {
				time.Sleep(time.Until(s.lim.reserve(n)))
			}
			m, err := s.ResponseWriter.Write(b[:n])
			s.written += m
			total += m
			if err != nil {
				return total, err
			}
			b = b[n:]
			_ = http.NewResponseController(s.ResponseWriter).Flush()
		}
		if s.dropAfter >= 0 && s.written >= s.dropAfter {
			panic(http.ErrAbortHandler)
		}
	}
	return total, nil
}

// controlRequest is the body of PUT /rules.
type controlRequest struct {
	Rules   []string `json:"rules"`
	Default string   `json:"default"`
}

// BuildConfig parses rule specs and a default mode into a Config.
func BuildConfig(rules []string, def string) (*Config, error) {
	c := &Config{}
	for _, s := range rules {
		r, err := ParseRule(s)
		if err != nil {
			return nil, err
		}
		c.Rules = append(c.Rules, r)
	}
	d, err := ParseMode(def)
	if err != nil {
		return nil, err
	}
	c.Default = d
	return c, nil
}

// ControlHandler serves the control port: PUT /rules replaces the rules and
// the default mode (an empty body object resets to pass-through), GET /rules
// shows them. It answers only loopback clients addressed by a loopback host.
func (p *Proxy) ControlHandler(defaultSpec func() string) http.Handler {
	mux := http.NewServeMux()
	var specs atomic.Pointer[controlRequest]
	specs.Store(&controlRequest{Default: defaultSpec()})
	mux.HandleFunc("/rules", func(w http.ResponseWriter, r *http.Request) {
		switch r.Method {
		case http.MethodGet:
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(specs.Load())
		case http.MethodPut:
			var req controlRequest
			if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 64<<10)).Decode(&req); err != nil {
				http.Error(w, err.Error(), http.StatusBadRequest)
				return
			}
			c, err := BuildConfig(req.Rules, req.Default)
			if err != nil {
				http.Error(w, err.Error(), http.StatusBadRequest)
				return
			}
			p.SetConfig(c)
			specs.Store(&req)
			p.logf.Printf("control: %d rules, default %q", len(req.Rules), req.Default)
			w.WriteHeader(http.StatusNoContent)
		default:
			w.Header().Set("Allow", "GET, PUT")
			http.Error(w, "method not allowed", http.StatusMethodNotAllowed)
		}
	})
	return loopbackOnly(mux)
}

func loopbackOnly(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		peer, _, err := net.SplitHostPort(r.RemoteAddr)
		host, _, herr := net.SplitHostPort(r.Host)
		if herr != nil {
			host = r.Host
		}
		if err != nil || !isLoopback(peer) || !isLoopback(host) {
			http.Error(w, "control port is localhost only", http.StatusForbidden)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func isLoopback(host string) bool {
	if host == "localhost" {
		return true
	}
	ip := net.ParseIP(host)
	return ip != nil && ip.IsLoopback()
}
