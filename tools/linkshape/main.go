// Command linkshape is a proxy that imitates a connection that is up but
// useless: slow, hanging or dropping, for the whole link or for single paths.
// It exists to check how the apps behave on a bad link (ARGY-232) and to cap
// a download's speed (ARGY-235). Development use only: there is no default
// target, and nothing here should ever point at production.
//
// The one command, to put a phone on the LAN in front of the dev server on
// port 8097 (run from the repo root; the listen address is the box's LAN side,
// 0.0.0.0 makes it reachable from the phone, and the app's server URL becomes
// http://<box LAN address>:8100):
//
//	go run ./tools/linkshape -listen 0.0.0.0:8100 -target 127.0.0.1:8097
//
// With no shaping flag that is a plain pass-through. Shape the whole link with
//
//	-kbps N          cap responses at N kilobits per second (shared by all
//	                 concurrent responses, so a transfer of S bytes takes
//	                 S*8/(N*1000) seconds)
//	-delay D         wait D (for example 2s) before forwarding each request
//	-hang            accept connections and never answer: not refused, not closed
//	-drop-after N    cut the connection after N response body bytes
//	-drop-pct P      apply -drop-after (0 bytes if unset) to P percent of requests
//
// and single paths with the repeatable -rule 'METHOD /path-regex=mode[:arg]'.
// METHOD is GET, POST and so on, or * for any. The regex is unanchored and
// matched against the path without its query. The first matching rule wins;
// requests no rule matches get the global flags. A mode is pass, hang,
// delay:D, kbps:N, status:N, drop-after:N or drop-pct:P, and modes combine
// with commas:
//
//	-rule 'GET ^/api/v1/progress=hang' -rule 'GET /segment=kbps:300,delay:1s'
//
// The control port (-control, default 127.0.0.1:8101, 127.0.0.1 or ::1 only)
// replaces the rules while the proxy runs, without dropping connections:
//
//	curl -X PUT localhost:8101/rules -d '{"rules":["GET ^/ping$=status:503"],"default":"hang"}'
//	curl -X PUT localhost:8101/rules -d '{}'      # back to pass-through
//	curl localhost:8101/rules                     # what is in force
//
// The log has one line per request: the method and path, never headers,
// tokens or the query string. Standard library only.
package main

import (
	"context"
	"errors"
	"flag"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"os/signal"
	"strings"
	"time"
)

type ruleFlags []string

func (r *ruleFlags) String() string     { return strings.Join(*r, "; ") }
func (r *ruleFlags) Set(s string) error { *r = append(*r, s); return nil }

func main() {
	if err := run(context.Background(), os.Args[1:], os.Stderr); err != nil {
		fmt.Fprintln(os.Stderr, "linkshape:", err)
		os.Exit(1)
	}
}

func run(ctx context.Context, args []string, out *os.File) error {
	fs := flag.NewFlagSet("linkshape", flag.ContinueOnError)
	listen := fs.String("listen", "127.0.0.1:8100", "address to listen on; 0.0.0.0:PORT for a phone on the LAN")
	target := fs.String("target", "", "host:port to forward to, for example 127.0.0.1:8097 (required)")
	control := fs.String("control", "127.0.0.1:8101", "control port, loopback only; empty disables it")
	kbps := fs.Int("kbps", 0, "cap responses at this many kilobits per second")
	delay := fs.Duration("delay", 0, "wait this long before forwarding each request")
	hang := fs.Bool("hang", false, "accept connections and never answer")
	dropAfter := fs.Int("drop-after", -1, "cut the connection after this many response body bytes")
	dropPct := fs.Int("drop-pct", 0, "apply -drop-after to this percent of requests")
	var rules ruleFlags
	fs.Var(&rules, "rule", "per-path rule 'METHOD /path-regex=mode[:arg]'; repeatable, first match wins")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *target == "" {
		return errors.New("-target is required (for the dev server: 127.0.0.1:8097)")
	}
	if _, _, err := net.SplitHostPort(*target); err != nil {
		return fmt.Errorf("-target %q: %w", *target, err)
	}
	defSpec := globalSpec(*kbps, *delay, *hang, *dropAfter, *dropPct)
	cfg, err := BuildConfig(rules, defSpec)
	if err != nil {
		return err
	}
	if *control != "" {
		if err := checkLoopbackAddr(*control); err != nil {
			return fmt.Errorf("-control: %w", err)
		}
	}

	logf := log.New(out, "", log.LstdFlags|log.Lmicroseconds)
	p := NewProxy(*target, cfg, logf)
	defer p.Close()

	ln, err := net.Listen("tcp", *listen)
	if err != nil {
		return err
	}
	errc := make(chan error, 2)
	go func() { errc <- p.Serve(ln) }()
	logf.Printf("listening on %s, forwarding to %s, default %q, %d rules", ln.Addr(), *target, defSpec, len(rules))

	if *control != "" {
		cln, err := net.Listen("tcp", *control)
		if err != nil {
			return err
		}
		csrv := &http.Server{Handler: p.ControlHandler(func() string { return defSpec }), ReadHeaderTimeout: 5 * time.Second}
		defer func() { _ = csrv.Close() }()
		go func() { errc <- csrv.Serve(cln) }()
		logf.Printf("control on %s", cln.Addr())
	}

	ctx, stop := signal.NotifyContext(ctx, os.Interrupt)
	defer stop()
	select {
	case <-ctx.Done():
		return nil
	case err := <-errc:
		return err
	}
}

// globalSpec renders the global flags as a mode spec.
func globalSpec(kbps int, delay time.Duration, hang bool, dropAfter, dropPct int) string {
	var s []string
	if kbps > 0 {
		s = append(s, fmt.Sprintf("kbps:%d", kbps))
	}
	if delay > 0 {
		s = append(s, "delay:"+delay.String())
	}
	if hang {
		s = append(s, "hang")
	}
	if dropAfter >= 0 {
		s = append(s, fmt.Sprintf("drop-after:%d", dropAfter))
	}
	if dropPct > 0 {
		s = append(s, fmt.Sprintf("drop-pct:%d", dropPct))
	}
	return strings.Join(s, ",")
}

// checkLoopbackAddr rejects a control address that is not loopback.
func checkLoopbackAddr(addr string) error {
	host, _, err := net.SplitHostPort(addr)
	if err != nil {
		return err
	}
	if !isLoopback(host) {
		return fmt.Errorf("%q is not a loopback address; the control port is localhost only", addr)
	}
	return nil
}
