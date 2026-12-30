package main

import (
	"errors"
	"fmt"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

// Mode is what happens to one request. Items combine: "delay:2s,kbps:200".
// The zero value is not usable; build one with ParseMode.
type Mode struct {
	Hang      bool
	Delay     time.Duration
	Status    int      // 0 = forward to the target
	DropAfter int      // response body bytes sent before the connection is cut; -1 = never
	DropPct   int      // percent of requests that are cut at DropAfter (0 = DropAfter applies to all)
	KBPS      int      // response cap in kilobits per second; 0 = unshaped
	limiter   *limiter // shared by every response this mode shapes
}

// ParseMode reads "pass", or a comma-separated list of hang, delay:D,
// status:N, kbps:N, drop-after:BYTES and drop-pct:P.
func ParseMode(spec string) (Mode, error) {
	m := Mode{DropAfter: -1}
	for _, item := range strings.Split(strings.TrimSpace(spec), ",") {
		item = strings.TrimSpace(item)
		name, arg, _ := strings.Cut(item, ":")
		var err error
		switch name {
		case "", "pass":
		case "hang":
			m.Hang = true
		case "delay":
			m.Delay, err = time.ParseDuration(arg)
			if err == nil && m.Delay < 0 {
				err = errors.New("negative")
			}
		case "status":
			m.Status, err = strconv.Atoi(arg)
			if err == nil && (m.Status < 100 || m.Status > 599) {
				err = errors.New("not an HTTP status")
			}
		case "kbps":
			m.KBPS, err = strconv.Atoi(arg)
			if err == nil && m.KBPS <= 0 {
				err = errors.New("must be positive")
			}
		case "drop-after":
			m.DropAfter, err = strconv.Atoi(arg)
			if err == nil && m.DropAfter < 0 {
				err = errors.New("negative")
			}
		case "drop-pct":
			m.DropPct, err = strconv.Atoi(arg)
			if err == nil && (m.DropPct < 0 || m.DropPct > 100) {
				err = errors.New("want 0 to 100")
			}
		default:
			return Mode{}, fmt.Errorf("unknown mode %q", name)
		}
		if err != nil {
			return Mode{}, fmt.Errorf("mode %q: %w", item, err)
		}
	}
	if m.DropPct > 0 && m.DropAfter < 0 {
		m.DropAfter = 0 // a dropped request is cut before any response
	}
	if m.KBPS > 0 {
		m.limiter = newLimiter(m.KBPS)
	}
	return m, nil
}

// Rule sends the requests it matches to its mode.
type Rule struct {
	Method string // "" matches any method
	Path   *regexp.Regexp
	Mode   Mode
	Spec   string
}

// ParseRule reads 'METHOD /path-regex=mode[:arg]'. METHOD may be * for any.
// The regex is matched, unanchored, against the request path without its
// query; anchor it with ^ and $ when that matters. The mode is whatever
// follows the last "=".
func ParseRule(spec string) (Rule, error) {
	i := strings.LastIndex(spec, "=")
	if i < 0 {
		return Rule{}, fmt.Errorf("rule %q: want 'METHOD /regex=mode'", spec)
	}
	match, modeSpec := spec[:i], spec[i+1:]
	method, pattern, ok := strings.Cut(strings.TrimSpace(match), " ")
	if !ok || strings.TrimSpace(pattern) == "" {
		return Rule{}, fmt.Errorf("rule %q: want 'METHOD /regex=mode'", spec)
	}
	re, err := regexp.Compile(strings.TrimSpace(pattern))
	if err != nil {
		return Rule{}, fmt.Errorf("rule %q: %w", spec, err)
	}
	mode, err := ParseMode(modeSpec)
	if err != nil {
		return Rule{}, fmt.Errorf("rule %q: %w", spec, err)
	}
	if method == "*" || strings.EqualFold(method, "any") {
		method = ""
	}
	return Rule{Method: strings.ToUpper(method), Path: re, Mode: mode, Spec: spec}, nil
}

// Config is the whole shaping state; the control port swaps it atomically.
type Config struct {
	Rules   []Rule
	Default Mode // for requests no rule matches
}

// Pick returns the mode for a request: the first matching rule, else Default.
func (c *Config) Pick(method, path string) Mode {
	for i := range c.Rules {
		r := &c.Rules[i]
		if (r.Method == "" || r.Method == method) && r.Path.MatchString(path) {
			return r.Mode
		}
	}
	return c.Default
}

// limiter paces bytes at a fixed rate. It is shared by every response a mode
// shapes, so two concurrent downloads split the link as they would a real one.
// Each reservation is a slot on one timeline, so a slow wake-up does not make
// the next slot late: the rate holds over the whole transfer.
type limiter struct {
	mu   sync.Mutex
	next time.Time
	bps  float64 // bytes per second
}

func newLimiter(kbps int) *limiter {
	return &limiter{bps: float64(kbps) * 1000 / 8}
}

// maxBehind is how far the timeline may trail the clock before it resets.
const maxBehind = 250 * time.Millisecond

// reserve books n bytes and returns when the last of them may be sent.
func (l *limiter) reserve(n int) time.Time {
	l.mu.Lock()
	defer l.mu.Unlock()
	now := time.Now()
	// An idle link starts fresh, but a send that woke late keeps its debt
	// (up to maxBehind) so the average rate holds over the whole transfer.
	if floor := now.Add(-maxBehind); l.next.Before(floor) {
		l.next = floor
	}
	l.next = l.next.Add(time.Duration(float64(n) / l.bps * float64(time.Second)))
	return l.next
}
