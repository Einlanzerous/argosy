package stevedore

import (
	"context"
	"time"

	"github.com/Einlanzerous/argosy/internal/mediasource"
)

// A file still being copied into the library is not ready to catalogue: its size
// is short of the final one, a probe of it may fail, and it plays truncated
// (ARGY-354). Sonarr and Radarr import by copying under the final name once the
// library sits on a different disk from the downloads, so a sweep that lands
// mid-copy sees a real-looking file of the wrong size.
const (
	// defaultSettleAge is how long ago a new or changed file must last have been
	// written before it is catalogued. A copy writes continuously, so its mtime is
	// "now" while it runs; this only has to outlast a pause between writes.
	defaultSettleAge = 30 * time.Second
	// defaultSettleGap is the pause between two looks at a file whose mtime looks
	// old. mtime alone is not enough: a copy that carries the source's mtime across
	// early, or a filesystem that reports a stale one, would pass the age check
	// while still growing. One gap covers every candidate in a sweep.
	defaultSettleGap = 2 * time.Second
	// futureSkew is how far ahead of the clock an mtime may be and still count as a
	// recent write. Beyond it the timestamp is wrong (another host's clock, a tool
	// that stamped a release date), says nothing about a copy in progress, and is
	// ignored; otherwise the file would be deferred until the clock caught up.
	futureSkew = time.Minute
)

// settle splits a walk into files that are ready and files that look unsettled.
//
// Only a file that is new, or whose size differs from its row, is ever deferred;
// a file that matches its row is what the last sweep already recorded, so
// touching it changes nothing. A candidate is unsettled when it was modified
// within settleAge, or when its size changed between this walk and a second look
// settleGap later.
//
// rowSize maps a path to its row's file_size; absent means no row. Both knobs at
// zero turn the check off.
func (s *Scanner) settle(ctx context.Context, src mediasource.Source, entries []mediasource.Entry, rowSize map[string]*int64) (settled, deferred []mediasource.Entry) {
	if s.settleAge <= 0 && s.settleGap <= 0 {
		return entries, nil
	}
	now := time.Now()
	var recheck []mediasource.Entry
	for _, e := range entries {
		if sz, ok := rowSize[e.Path]; ok && sz != nil && *sz == e.Size {
			settled = append(settled, e)
			continue
		}
		age := now.Sub(e.ModTime)
		if s.settleAge > 0 && age < s.settleAge && age > -futureSkew {
			deferred = append(deferred, e)
			continue
		}
		recheck = append(recheck, e)
	}
	stater, ok := src.(mediasource.Stater)
	if len(recheck) == 0 || !ok || s.settleGap <= 0 {
		return append(settled, recheck...), deferred
	}
	select {
	case <-ctx.Done():
		// Cancelled: catalogue nothing we could not confirm.
		return settled, append(deferred, recheck...)
	case <-time.After(s.settleGap):
	}
	for _, e := range recheck {
		again, err := stater.Stat(ctx, e.Path)
		if err != nil || again.Size != e.Size {
			deferred = append(deferred, e)
			continue
		}
		settled = append(settled, e)
	}
	return settled, deferred
}

// holdForSettle keeps vanished rows from prune while the files that replace them
// finish copying. It reuses the carry hold-back (ARGY-238): prune skips a row with
// carry_held_since for carryHoldBack, and the carry or ingest that follows clears
// it. The row is not held forever: a copy that never settles stops protecting it
// after the hour, exactly as a carry that keeps failing does.
func (s *Scanner) holdForSettle(ctx context.Context, ids []string) error {
	if len(ids) == 0 {
		return nil
	}
	_, err := s.pool.Exec(ctx,
		`UPDATE media_items SET carry_held_since = COALESCE(carry_held_since, now())
		  WHERE id = ANY($1::uuid[])`, ids)
	return err
}
