package main

import (
	"bufio"
	"bytes"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

// upstream is the in-process stand-in for the Argosy dev server.
func upstream(t *testing.T) (addr string, sse chan string) {
	t.Helper()
	sse = make(chan string)
	mux := http.NewServeMux()
	mux.HandleFunc("/api/v1/item", func(w http.ResponseWriter, _ *http.Request) { _, _ = io.WriteString(w, "item") })
	mux.HandleFunc("/api/v1/progress", func(w http.ResponseWriter, _ *http.Request) { _, _ = io.WriteString(w, "progress") })
	mux.HandleFunc("/blob/", func(w http.ResponseWriter, r *http.Request) {
		var n int
		_, _ = fmt.Sscanf(r.URL.Path, "/blob/%d", &n)
		w.Header().Set("Content-Length", fmt.Sprint(n))
		_, _ = w.Write(make([]byte, n))
	})
	mux.HandleFunc("/range", func(w http.ResponseWriter, r *http.Request) {
		http.ServeContent(w, r, "r", time.Time{}, strings.NewReader("0123456789"))
	})
	mux.HandleFunc("/events", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/event-stream")
		fl := w.(http.Flusher)
		fl.Flush()
		for {
			select {
			case ev := <-sse:
				_, _ = io.WriteString(w, "data: "+ev+"\n\n")
				fl.Flush()
			case <-r.Context().Done():
				return
			}
		}
	})
	srv := httptest.NewServer(mux)
	t.Cleanup(srv.Close)
	return srv.Listener.Addr().String(), sse
}

func startProxy(t *testing.T, target string, rules []string, def string) (*Proxy, string, *bytes.Buffer) {
	t.Helper()
	cfg, err := BuildConfig(rules, def)
	if err != nil {
		t.Fatal(err)
	}
	logs := &lockedBuf{}
	p := NewProxy(target, cfg, log.New(logs, "", 0))
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	if err != nil {
		t.Fatal(err)
	}
	go func() { _ = p.Serve(ln) }()
	t.Cleanup(p.Close)
	return p, ln.Addr().String(), &logs.Buffer
}

type lockedBuf struct {
	mu sync.Mutex
	bytes.Buffer
}

func (l *lockedBuf) Write(b []byte) (int, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.Buffer.Write(b)
}

func client() *http.Client {
	return &http.Client{Transport: &http.Transport{DisableKeepAlives: true}, Timeout: 20 * time.Second}
}

func get(t *testing.T, url string) (int, string) {
	t.Helper()
	resp, err := client().Get(url)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = resp.Body.Close() }()
	b, _ := io.ReadAll(resp.Body)
	return resp.StatusCode, string(b)
}

func TestPassThrough(t *testing.T) {
	up, _ := upstream(t)
	_, addr, _ := startProxy(t, up, nil, "")
	if code, body := get(t, "http://"+addr+"/api/v1/item"); code != 200 || body != "item" {
		t.Fatalf("got %d %q", code, body)
	}
}

// A kept-alive connection carries several requests; each is matched on its
// own, and a rule on one path does not touch another.
func TestPerPathRulesOnOneConnection(t *testing.T) {
	up, _ := upstream(t)
	_, addr, _ := startProxy(t, up, []string{
		"GET ^/api/v1/progress$=status:503",
		"POST /api/v1/item=status:500",
		"GET /api/v1/=status:418", // never reached for progress: first match wins
	}, "")
	conn, err := net.Dial("tcp", addr)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = conn.Close() }()
	br := bufio.NewReader(conn)
	do := func(method, path string) (int, string) {
		t.Helper()
		_ = conn.SetDeadline(time.Now().Add(5 * time.Second))
		_, _ = fmt.Fprintf(conn, "%s %s HTTP/1.1\r\nHost: x\r\nContent-Length: 0\r\n\r\n", method, path)
		resp, err := http.ReadResponse(br, nil)
		if err != nil {
			t.Fatalf("%s %s: %v", method, path, err)
		}
		b, _ := io.ReadAll(resp.Body)
		return resp.StatusCode, string(b)
	}
	steps := []struct {
		method, path string
		code         int
		body         string
	}{
		{"GET", "/api/v1/progress", 503, ""},
		{"GET", "/api/v1/item", 418, ""},
		{"POST", "/api/v1/item", 500, ""},
		{"GET", "/events-not", 404, ""}, // unmatched: forwarded, upstream 404s
		{"GET", "/api/v1/progress?token=secret", 503, ""},
	}
	for _, s := range steps {
		code, _ := do(s.method, s.path)
		if code != s.code {
			t.Fatalf("%s %s: status %d, want %d", s.method, s.path, code, s.code)
		}
	}
}

// A per-path hang on the progress GET leaves the item GET answering.
func TestPerPathHangLeavesOthersAnswering(t *testing.T) {
	up, _ := upstream(t)
	_, addr, _ := startProxy(t, up, []string{"GET ^/api/v1/progress$=hang"}, "")

	hung := make(chan error, 1)
	go func() {
		c := &http.Client{Timeout: 700 * time.Millisecond}
		resp, err := c.Get("http://" + addr + "/api/v1/progress")
		if err == nil {
			_ = resp.Body.Close()
		}
		hung <- err
	}()
	if code, body := get(t, "http://"+addr+"/api/v1/item"); code != 200 || body != "item" {
		t.Fatalf("item while progress hangs: %d %q", code, body)
	}
	err := <-hung
	var ne net.Error
	if !errors.As(err, &ne) || !ne.Timeout() {
		t.Fatalf("progress should hang until the client times out, got %v", err)
	}
}

// Global -hang accepts and never answers: the connection stays open and
// silent (not refused, not closed), including for bytes that are not HTTP.
func TestGlobalHangHoldsConnectionOpen(t *testing.T) {
	up, _ := upstream(t)
	_, addr, _ := startProxy(t, up, nil, "hang")
	for _, payload := range []string{"GET /api/v1/item HTTP/1.1\r\nHost: x\r\n\r\n", "\x16\x03\x01\x00\x05hello"} {
		conn, err := net.Dial("tcp", addr)
		if err != nil {
			t.Fatalf("connection refused: %v", err)
		}
		_, _ = io.WriteString(conn, payload)
		_ = conn.SetReadDeadline(time.Now().Add(600 * time.Millisecond))
		n, err := conn.Read(make([]byte, 1))
		var ne net.Error
		if n != 0 || !errors.As(err, &ne) || !ne.Timeout() {
			t.Fatalf("want a silent open connection, read %d bytes, err %v", n, err)
		}
		// Still open: a write goes through and a later read still times out.
		if _, err := io.WriteString(conn, "x"); err != nil {
			t.Fatalf("connection closed: %v", err)
		}
		_ = conn.Close()
	}
}

// A keep-alive connection that is already open is hung too when the control
// port switches the default to hang.
func TestHangAppliesToRequestsOnOpenConnection(t *testing.T) {
	up, _ := upstream(t)
	p, addr, _ := startProxy(t, up, nil, "")
	conn, _ := net.Dial("tcp", addr)
	defer func() { _ = conn.Close() }()
	br := bufio.NewReader(conn)
	_, _ = fmt.Fprint(conn, "GET /api/v1/item HTTP/1.1\r\nHost: x\r\n\r\n")
	resp, err := http.ReadResponse(br, nil)
	if err != nil {
		t.Fatal(err)
	}
	_, _ = io.Copy(io.Discard, resp.Body)
	cfg, _ := BuildConfig(nil, "hang")
	p.SetConfig(cfg)
	_ = conn.SetReadDeadline(time.Now().Add(500 * time.Millisecond))
	_, _ = fmt.Fprint(conn, "GET /api/v1/item HTTP/1.1\r\nHost: x\r\n\r\n")
	_, err = br.ReadByte()
	var ne net.Error
	if !errors.As(err, &ne) || !ne.Timeout() {
		t.Fatalf("want a timeout, got %v", err)
	}
}

func TestControlPortReplacesRules(t *testing.T) {
	up, _ := upstream(t)
	p, addr, _ := startProxy(t, up, nil, "")
	ctl := httptest.NewServer(p.ControlHandler(func() string { return "" }))
	defer ctl.Close()

	put := func(body string) int {
		req, _ := http.NewRequest(http.MethodPut, ctl.URL+"/rules", strings.NewReader(body))
		resp, err := http.DefaultClient.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		_ = resp.Body.Close()
		return resp.StatusCode
	}
	if code, _ := get(t, "http://"+addr+"/api/v1/item"); code != 200 {
		t.Fatal("pass-through expected first")
	}
	if c := put(`{"rules":["GET ^/api/v1/item$=status:503"]}`); c != http.StatusNoContent {
		t.Fatalf("PUT: %d", c)
	}
	if code, _ := get(t, "http://"+addr+"/api/v1/item"); code != 503 {
		t.Fatalf("rule not applied: %d", code)
	}
	// A replacement, not an addition: the 503 rule is gone.
	if c := put(`{"rules":["GET ^/api/v1/progress$=status:502"]}`); c != http.StatusNoContent {
		t.Fatalf("PUT: %d", c)
	}
	if code, _ := get(t, "http://"+addr+"/api/v1/item"); code != 200 {
		t.Fatalf("old rule survived: %d", code)
	}
	if code, _ := get(t, "http://"+addr+"/api/v1/progress"); code != 502 {
		t.Fatalf("new rule not applied: %d", code)
	}
	if c := put(`{"rules":["GET /x=nonsense"]}`); c != http.StatusBadRequest {
		t.Fatalf("bad rule should be 400, got %d", c)
	}
	if code, _ := get(t, "http://"+addr+"/api/v1/progress"); code != 502 {
		t.Fatal("a rejected PUT must leave the rules as they were")
	}
	if c := put(`{}`); c != http.StatusNoContent {
		t.Fatal(c)
	}
	if code, _ := get(t, "http://"+addr+"/api/v1/progress"); code != 200 {
		t.Fatalf("reset failed: %d", code)
	}
}

func TestControlPortIsLocalhostOnly(t *testing.T) {
	for _, a := range []string{"0.0.0.0:8101", ":8101", "192.168.50.3:8101", "[::]:8101"} {
		if checkLoopbackAddr(a) == nil {
			t.Errorf("%s accepted", a)
		}
	}
	for _, a := range []string{"127.0.0.1:8101", "[::1]:8101", "localhost:8101"} {
		if err := checkLoopbackAddr(a); err != nil {
			t.Errorf("%s: %v", a, err)
		}
	}
	p, _, _ := startProxy(t, "127.0.0.1:1", nil, "")
	h := p.ControlHandler(func() string { return "" })
	for remote, want := range map[string]int{"127.0.0.1:5555": 200, "192.168.50.9:5555": 403} {
		req := httptest.NewRequest(http.MethodGet, "http://127.0.0.1:8101/rules", nil)
		req.RemoteAddr = remote
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, req)
		if rec.Code != want {
			t.Errorf("from %s: %d, want %d", remote, rec.Code, want)
		}
	}
	req := httptest.NewRequest(http.MethodGet, "http://evil.example/rules", nil)
	req.RemoteAddr = "127.0.0.1:5555"
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	if rec.Code != 403 {
		t.Errorf("non-loopback Host: %d", rec.Code)
	}
}

// within checks got against want to the plan's 20 percent.
func within(got, want time.Duration) bool {
	return got >= want*80/100 && got <= want*120/100
}

// S bytes at N kbps take S*8/(N*1000) seconds, within 20 percent. The pacer
// books slots on one timeline, so a loaded runner delays the start but does
// not stretch the transfer; the tolerance is the plan's.
func TestKBPSTransferTime(t *testing.T) {
	for _, c := range []struct {
		name  string
		bytes int
		kbps  int
	}{{"512KB at 1000kbps", 512 * 1024, 1000}, {"100KB at 200kbps", 100 * 1024, 200}} {
		t.Run(c.name, func(t *testing.T) {
			t.Parallel()
			up, _ := upstream(t)
			_, addr, _ := startProxy(t, up, nil, fmt.Sprintf("kbps:%d", c.kbps))
			want := time.Duration(float64(c.bytes) * 8 / float64(c.kbps*1000) * float64(time.Second))
			start := time.Now()
			resp, err := client().Get(fmt.Sprintf("http://%s/blob/%d", addr, c.bytes))
			if err != nil {
				t.Fatal(err)
			}
			n, err := io.Copy(io.Discard, resp.Body)
			_ = resp.Body.Close()
			got := time.Since(start)
			if err != nil || n != int64(c.bytes) {
				t.Fatalf("read %d of %d bytes: %v", n, c.bytes, err)
			}
			if !within(got, want) {
				t.Fatalf("took %v, want %v within 20%%", got, want)
			}
		})
	}
}

func TestDropAfterCutsTheBody(t *testing.T) {
	up, _ := upstream(t)
	_, addr, _ := startProxy(t, up, []string{"GET ^/blob/=drop-after:1000"}, "")
	resp, err := client().Get("http://" + addr + "/blob/5000")
	if err != nil {
		t.Fatal(err)
	}
	n, err := io.Copy(io.Discard, resp.Body)
	_ = resp.Body.Close()
	if err == nil || n != 1000 {
		t.Fatalf("read %d bytes, err %v; want 1000 then a cut", n, err)
	}
}

func TestDropPctZeroBytesIsNoResponse(t *testing.T) {
	up, _ := upstream(t)
	_, addr, _ := startProxy(t, up, nil, "drop-pct:100")
	if _, err := client().Get("http://" + addr + "/api/v1/item"); err == nil {
		t.Fatal("want the connection cut with no response")
	}
}

// Beacon (SSE), range requests and unshaped bodies pass through unbuffered.
func TestStreamsAndRangesPassThrough(t *testing.T) {
	up, sse := upstream(t)
	_, addr, _ := startProxy(t, up, nil, "")

	resp, err := http.Get("http://" + addr + "/events")
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = resp.Body.Close() }()
	br := bufio.NewReader(resp.Body)
	for _, ev := range []string{"one", "two"} {
		sse <- ev // sent only after the previous one was read: any buffering deadlocks
		got := make(chan string, 1)
		go func() { l, _ := br.ReadString('\n'); got <- l }()
		select {
		case l := <-got:
			if l != "data: "+ev+"\n" {
				t.Fatalf("got %q", l)
			}
			_, _ = br.ReadString('\n')
		case <-time.After(3 * time.Second):
			t.Fatalf("event %q was buffered", ev)
		}
	}

	req, _ := http.NewRequest("GET", "http://"+addr+"/range", nil)
	req.Header.Set("Range", "bytes=2-5")
	r2, err := client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	b, _ := io.ReadAll(r2.Body)
	_ = r2.Body.Close()
	if r2.StatusCode != 206 || string(b) != "2345" || r2.Header.Get("Content-Range") != "bytes 2-5/10" {
		t.Fatalf("range: %d %q %q", r2.StatusCode, b, r2.Header.Get("Content-Range"))
	}
}

func TestDelay(t *testing.T) {
	up, _ := upstream(t)
	_, addr, _ := startProxy(t, up, nil, "delay:300ms")
	start := time.Now()
	get(t, "http://"+addr+"/api/v1/item")
	if time.Since(start) < 300*time.Millisecond {
		t.Fatal("not delayed")
	}
}

// The log carries the method and path, nothing else.
func TestLogHasMethodAndPathOnly(t *testing.T) {
	up, _ := upstream(t)
	_, addr, logs := startProxy(t, up, nil, "")
	req, _ := http.NewRequest("GET", "http://"+addr+"/api/v1/item?token=SECRETQ", nil)
	req.Header.Set("Authorization", "Bearer SECRETH")
	resp, err := client().Do(req)
	if err != nil {
		t.Fatal(err)
	}
	_ = resp.Body.Close()
	out := logs.String()
	if out != "GET /api/v1/item\n" {
		t.Fatalf("log %q", out)
	}
}

func TestParse(t *testing.T) {
	for _, bad := range []string{"GET /x", "GET =hang", "/x=hang", "GET /x=kbps:0", "GET /x=status:99", "GET /(=hang", "GET /x=drop-pct:101"} {
		if _, err := ParseRule(bad); err == nil {
			t.Errorf("%q accepted", bad)
		}
	}
	r, err := ParseRule("* /a=b/c=delay:1s,status:503") // an "=" inside the regex is fine
	if err != nil || r.Method != "" || r.Mode.Status != 503 || r.Mode.Delay != time.Second || !r.Path.MatchString("/a=b/c") {
		t.Fatalf("%+v %v", r, err)
	}
	if got := globalSpec(200, time.Second, true, 10, 5); got != "kbps:200,delay:1s,hang,drop-after:10,drop-pct:5" {
		t.Fatal(got)
	}
}

func TestRunRequiresTarget(t *testing.T) {
	if err := run(t.Context(), nil, os.Stderr); err == nil || !strings.Contains(err.Error(), "-target") {
		t.Fatalf("got %v", err)
	}
	if err := run(t.Context(), []string{"-target", "127.0.0.1:1", "-control", "0.0.0.0:8101"}, os.Stderr); err == nil {
		t.Fatal("a non-loopback control address must be refused")
	}
}

// A hang default does not override per-path rules on a fresh connection:
// everything hangs except what a rule matches.
func TestHangDefaultWithRulesStillMatches(t *testing.T) {
	up, _ := upstream(t)
	_, addr, _ := startProxy(t, up, []string{"GET ^/api/v1/item$=status:503"}, "hang")
	if code, _ := get(t, "http://"+addr+"/api/v1/item"); code != 503 {
		t.Fatalf("rule lost to the hang default: %d", code)
	}
	c := &http.Client{Timeout: 500 * time.Millisecond, Transport: &http.Transport{DisableKeepAlives: true}}
	resp, err := c.Get("http://" + addr + "/api/v1/progress")
	if err == nil {
		_ = resp.Body.Close()
		t.Fatal("unmatched request should hang")
	}
	var ne net.Error
	if !errors.As(err, &ne) || !ne.Timeout() {
		t.Fatalf("want a timeout, got %v", err)
	}
}
