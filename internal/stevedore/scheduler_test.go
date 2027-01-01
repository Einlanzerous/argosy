package stevedore

import (
	"context"
	"io"
	"log/slog"
	"os"
	"path/filepath"
	"strconv"
	"testing"
	"time"

	"github.com/Einlanzerous/argosy/internal/db"
	"github.com/Einlanzerous/argosy/internal/testdb"
	"github.com/jackc/pgx/v5/pgxpool"
)

func TestSchedulerScanOnce(t *testing.T) {
	dsn := testdb.DSN(t)
	ctx := context.Background()
	if err := db.Migrate(ctx, dsn); err != nil {
		t.Fatalf("migrate: %v", err)
	}
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatalf("pool: %v", err)
	}
	t.Cleanup(pool.Close)

	// A library rooted at a temp dir with one media file. ffprobe is absent in
	// CI, so probing warns and continues — the row is still ingested.
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "Big Buck Bunny (2008).mkv"), []byte("not-real-media"), 0o644); err != nil {
		t.Fatal(err)
	}

	suffix := strconv.FormatInt(time.Now().UnixNano(), 36)
	var accID, libID string
	if err := pool.QueryRow(ctx, `INSERT INTO accounts (name) VALUES ($1) RETURNING id::text`, "sched_"+suffix).Scan(&accID); err != nil {
		t.Fatal(err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO libraries (account_id, name, kind, root_path) VALUES ($1,$2,'mixed',$3) RETURNING id::text`,
		accID, "lib_"+suffix, dir).Scan(&libID); err != nil {
		t.Fatal(err)
	}

	// interval 0 + nil provider: a pure on-demand sweep with no TMDB calls.
	sched := NewScheduler(pool, slog.New(slog.NewTextHandler(io.Discard, nil)), "", nil, 0)
	// The file was written a moment ago; this test is about the sweep, not settling.
	sched.scannerHook = func(sc *Scanner) { sc.settleAge, sc.settleGap = 0, 0 }
	st := sched.scanOnce(ctx)

	if st.Running || st.FinishedAt == nil {
		t.Fatalf("post-sweep status = %+v, want finished and not running", st)
	}
	// The sweep covers every library; find ours. (Other libraries left by
	// sibling tests may have stale roots and surface errors — that's the
	// graceful per-library handling, and must not abort the sweep.)
	var mine *LibraryScan
	for i := range st.Libraries {
		if st.Libraries[i].LibraryID == libID {
			mine = &st.Libraries[i]
		}
	}
	if mine == nil || mine.Scanned < 1 || mine.Error != "" {
		t.Fatalf("my library result = %+v, want >=1 scanned and no error", mine)
	}
	if sched.Snapshot().Running {
		t.Errorf("snapshot still running")
	}
	if !sched.Trigger() {
		t.Errorf("Trigger() = false when idle, want true")
	}

	var rows int
	if err := pool.QueryRow(ctx, `SELECT count(*) FROM media_items WHERE library_id=$1`, libID).Scan(&rows); err != nil {
		t.Fatal(err)
	}
	if rows != 1 {
		t.Fatalf("media_items = %d, want 1", rows)
	}
}

// schedulerWithFreshFile is a scheduler over a library holding one file written
// just now, with a settle window long enough that the first sweep defers it.
func schedulerWithFreshFile(t *testing.T, interval time.Duration) (*Scheduler, *pgxpool.Pool, string) {
	t.Helper()
	dsn := testdb.DSN(t)
	ctx := context.Background()
	if err := db.Migrate(ctx, dsn); err != nil {
		t.Fatal(err)
	}
	pool, err := pgxpool.New(ctx, dsn)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(pool.Close)
	dir := t.TempDir()
	if err := os.WriteFile(filepath.Join(dir, "Fresh Film (2020).mkv"), []byte("bytes"), 0o644); err != nil {
		t.Fatal(err)
	}
	suffix := strconv.FormatInt(time.Now().UnixNano(), 36)
	var accID, libID string
	if err := pool.QueryRow(ctx, `INSERT INTO accounts (name) VALUES ($1) RETURNING id::text`, "retry_"+suffix).Scan(&accID); err != nil {
		t.Fatal(err)
	}
	if err := pool.QueryRow(ctx,
		`INSERT INTO libraries (account_id, name, kind, root_path) VALUES ($1,$2,'mixed',$3) RETURNING id::text`,
		accID, "lib_"+suffix, dir).Scan(&libID); err != nil {
		t.Fatal(err)
	}
	s := NewScheduler(pool, slog.New(slog.NewTextHandler(io.Discard, nil)), "", nil, interval)
	s.retryDelay = 50 * time.Millisecond
	s.scannerHook = func(sc *Scanner) { sc.settleAge, sc.settleGap = 400*time.Millisecond, 0 }
	return s, pool, libID
}

func itemCount(t *testing.T, pool *pgxpool.Pool, lib string) int {
	t.Helper()
	var n int
	if err := pool.QueryRow(context.Background(), `SELECT count(*) FROM media_items WHERE library_id=$1`, lib).Scan(&n); err != nil {
		t.Fatal(err)
	}
	return n
}

// With a periodic interval, a sweep that deferred a file sweeps again soon rather
// than in a full interval (here an hour).
func TestSchedulerSweepsAgainSoonAfterADeferral(t *testing.T) {
	s, pool, lib := schedulerWithFreshFile(t, time.Hour)
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { s.Run(ctx); close(done) }()
	t.Cleanup(func() { cancel(); <-done })

	deadline := time.Now().Add(10 * time.Second)
	for itemCount(t, pool, lib) == 0 {
		if time.Now().After(deadline) {
			t.Fatal("the deferred file was not catalogued by a follow-up sweep")
		}
		time.Sleep(50 * time.Millisecond)
	}
}

// Interval 0 is on-demand only, and a deferral does not change that.
func TestSchedulerOnDemandOnlyDoesNotRetry(t *testing.T) {
	s, pool, lib := schedulerWithFreshFile(t, 0)
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan struct{})
	go func() { s.Run(ctx); close(done) }()
	t.Cleanup(func() { cancel(); <-done })

	s.Trigger()
	time.Sleep(1500 * time.Millisecond) // well past the window and many retry delays
	if n := itemCount(t, pool, lib); n != 0 {
		t.Fatalf("media_items = %d, want 0: no sweep should run by itself at interval 0", n)
	}
}
