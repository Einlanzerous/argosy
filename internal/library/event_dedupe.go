package library

import (
	"sync"
	"time"
)

// eventDedupe remembers recently accepted playback event ids so a resend whose
// first response was lost is answered 204 and not logged a second time
// (ARGY-331).
//
// It is memory only. Events are log lines, nothing is stored (ARGY-313), so a
// durable table would be heavier than the thing it protects; the cost is that a
// server restart forgets what it saw, and a resend straddling a restart can log
// twice. The window is wider than the client's queue age, so within one server
// run no queued event can outlive its id.
//
// The zero value is ready to use.
type eventDedupe struct {
	mu   sync.Mutex
	seen map[string]time.Time
	// order holds keys oldest first, for eviction when the cap is hit.
	order []string
}

const (
	// dedupeTTL outlives maxEventAge, the oldest event the server accepts.
	dedupeTTL = 8 * 24 * time.Hour
	// dedupeCap bounds memory: ids are at most ~100 bytes, so a few MB at most.
	dedupeCap = 20000
)

// firstSeen records key and reports true, or reports false when key was already
// recorded and has not expired.
func (d *eventDedupe) firstSeen(key string, now time.Time) bool {
	d.mu.Lock()
	defer d.mu.Unlock()
	if d.seen == nil {
		d.seen = make(map[string]time.Time)
	}
	if at, ok := d.seen[key]; ok && now.Sub(at) < dedupeTTL {
		return false
	}
	d.seen[key] = now
	d.order = append(d.order, key)
	// Drop expired heads, then the oldest while over the cap. A key re-recorded
	// after expiry appears twice in order; the stale entry is skipped when the
	// map's timestamp is newer than what order implies.
	for len(d.order) > 0 {
		head := d.order[0]
		at, ok := d.seen[head]
		if ok && now.Sub(at) < dedupeTTL && len(d.seen) <= dedupeCap {
			break
		}
		d.order = d.order[1:]
		if ok && (now.Sub(at) >= dedupeTTL || len(d.seen) > dedupeCap) {
			delete(d.seen, head)
		}
	}
	return true
}
