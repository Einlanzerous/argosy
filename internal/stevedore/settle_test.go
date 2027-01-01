package stevedore

import (
	"bytes"
	"context"
	"errors"
	"io"
	"log/slog"
	"testing"
	"time"

	"github.com/Einlanzerous/argosy/internal/mediasource"
)

// fileState is one file as a copy in progress presents it: what the walk sees,
// and what a second look a moment later sees.
type fileState struct {
	data    []byte
	mtime   time.Time
	growsTo int // when > 0, Stat reports this size, as if the copy moved on
}

// copySource serves files with controllable mtimes and a Stat, unlike testSource
// whose files are all from 1970 and never change between looks.
type copySource struct{ files map[string]fileState }

func (c *copySource) Walk(_ context.Context, fn func(mediasource.Entry) error) error {
	for p, f := range c.files {
		if err := fn(mediasource.Entry{Path: p, Size: int64(len(f.data)), ModTime: f.mtime}); err != nil {
			return err
		}
	}
	return nil
}
func (c *copySource) LocalPath(string) (string, bool) { return "", false }
func (c *copySource) Open(_ context.Context, rel string) (io.ReadCloser, error) {
	return io.NopCloser(bytes.NewReader(c.files[rel].data)), nil
}
func (c *copySource) Stat(_ context.Context, rel string) (mediasource.Entry, error) {
	f := c.files[rel]
	size := int64(len(f.data))
	if f.growsTo > 0 {
		size = int64(f.growsTo)
	}
	return mediasource.Entry{Path: rel, Size: size, ModTime: f.mtime}, nil
}

var (
	longAgo = time.Unix(0, 0)
	justNow = func() time.Time { return time.Now() }
)

func settleFixture(t *testing.T) *identityFixture {
	f := newIdentityFixture(t)
	// The production window for age, a short gap so the tests don't idle.
	f.sc.settleAge = defaultSettleAge
	f.sc.settleGap = time.Millisecond
	return f
}

func TestNewScannerChecksForFilesStillCopying(t *testing.T) {
	sc := NewScanner(nil, slog.New(slog.NewTextHandler(io.Discard, nil)), "")
	if sc.settleAge <= 0 || sc.settleGap <= 0 {
		t.Fatalf("NewScanner settle = (%v, %v), want both on by default", sc.settleAge, sc.settleGap)
	}
}

func TestRecentlyWrittenNewFileWaitsForALaterSweep(t *testing.T) {
	f := settleFixture(t)
	p := "Movie (2020)/Movie (2020).mkv"
	src := &copySource{files: map[string]fileState{p: {data: blob(1, 2*mib), mtime: justNow()}}}

	res := f.scanSrc(src)
	if res.Deferred != 1 || res.Scanned != 0 || f.idOf(p) != "" {
		t.Fatalf("result = %+v, row %q; want the file deferred and not catalogued", res, f.idOf(p))
	}

	src.files[p] = fileState{data: blob(1, 2*mib), mtime: longAgo}
	res = f.scanSrc(src)
	if res.Deferred != 0 || res.Scanned != 1 || f.idOf(p) == "" {
		t.Fatalf("result = %+v; want it catalogued once settled", res)
	}
}

// An old mtime doesn't prove the copy is done (it may have been stamped early):
// a size that moves between two looks does.
func TestGrowingFileWithOldMtimeIsNotCatalogued(t *testing.T) {
	f := settleFixture(t)
	p := "Movie (2020)/Movie (2020).mkv"
	src := &copySource{files: map[string]fileState{p: {data: blob(1, 2*mib), mtime: longAgo, growsTo: 3 * mib}}}

	res := f.scanSrc(src)
	if res.Deferred != 1 || f.idOf(p) != "" {
		t.Fatalf("result = %+v, row %q; want the growing file deferred", res, f.idOf(p))
	}

	src.files[p] = fileState{data: blob(1, 3*mib), mtime: longAgo}
	res = f.scanSrc(src)
	if res.Scanned != 1 || f.idOf(p) == "" {
		t.Fatalf("result = %+v; want it catalogued on the sweep after it settles", res)
	}
	if n := f.count(`SELECT file_size FROM media_items WHERE library_id = $1 AND file_path = $2`, f.lib, p); n != 3*mib {
		t.Errorf("file_size = %d, want the final %d", n, 3*mib)
	}
}

func TestUpgradeCaughtMidCopyKeepsItsIdentity(t *testing.T) {
	f := settleFixture(t)
	oldPath := "Show/Season 1/Show S01E02 HDTV.mkv"
	newPath := "Show/Season 1/Show S01E02 WEBDL-1080p.mkv"

	f.scanSrc(&copySource{files: map[string]fileState{oldPath: {data: blob(1, 2*mib), mtime: longAgo}}})
	id := f.mustID(oldPath)
	f.watch(id, 600, true)

	// The old file is gone and the replacement is halfway across.
	src := &copySource{files: map[string]fileState{newPath: {data: blob(2, 2*mib), mtime: justNow()}}}
	res := f.scanSrc(src)
	if res.Removed != 0 || res.Carried != 0 || res.Deferred != 1 {
		t.Fatalf("mid-copy result = %+v, want nothing pruned, carried or catalogued", res)
	}
	if f.idOf(oldPath) != id || f.idOf(newPath) != "" {
		t.Fatalf("mid-copy rows: old %q new %q, want the old row untouched and none for the new file", f.idOf(oldPath), f.idOf(newPath))
	}

	// Still copying on the next sweep: still kept.
	if res = f.scanSrc(src); res.Removed != 0 || f.idOf(oldPath) != id {
		t.Fatalf("second mid-copy sweep = %+v, old row %q", res, f.idOf(oldPath))
	}

	src.files[newPath] = fileState{data: blob(2, 3*mib), mtime: longAgo}
	res = f.scanSrc(src)
	if res.Carried != 1 || res.Removed != 0 {
		t.Fatalf("settled result = %+v, want 1 carried", res)
	}
	if got := f.idOf(newPath); got != id {
		t.Fatalf("replacement is item %q, want the original %q", got, id)
	}
	if pos, watched, ok := f.playState(id); !ok || pos != 600 || !watched {
		t.Errorf("play_state = (%v, %v, present %v), want (600, watched)", pos, watched, ok)
	}
	if n := f.count(`SELECT count(*) FROM media_items WHERE library_id = $1 AND carry_held_since IS NOT NULL`, f.lib); n != 0 {
		t.Errorf("%d rows still held after the carry", n)
	}
}

func TestInPlaceReplacementKeepsItsRowUntilSettled(t *testing.T) {
	f := settleFixture(t)
	p := "Movie (2020)/Movie (2020).mkv"
	f.scanSrc(&copySource{files: map[string]fileState{p: {data: blob(1, 2*mib), mtime: longAgo}}})
	id := f.mustID(p)

	src := &copySource{files: map[string]fileState{p: {data: blob(2, 3*mib), mtime: justNow()}}}
	res := f.scanSrc(src)
	if res.Deferred != 1 || res.Removed != 0 || f.idOf(p) != id {
		t.Fatalf("result = %+v, id %q; want the row kept", res, f.idOf(p))
	}
	if n := f.count(`SELECT file_size FROM media_items WHERE id = $1`, id); n != 2*mib {
		t.Fatalf("file_size = %d while copying, want the old %d", n, 2*mib)
	}

	src.files[p] = fileState{data: blob(2, 3*mib), mtime: longAgo}
	f.scanSrc(src)
	if n := f.count(`SELECT file_size FROM media_items WHERE id = $1`, id); n != 3*mib || f.idOf(p) != id {
		t.Fatalf("file_size = %d, id %q; want the row updated in place", n, f.idOf(p))
	}
}

// A row whose file matches what's on disk is not re-examined, however fresh
// its mtime.
func TestUnchangedFileWithFreshMtimeIsNotDeferred(t *testing.T) {
	f := settleFixture(t)
	p := "Movie (2020)/Movie (2020).mkv"
	f.scanSrc(&copySource{files: map[string]fileState{p: {data: blob(1, 2*mib), mtime: longAgo}}})
	res := f.scanSrc(&copySource{files: map[string]fileState{p: {data: blob(1, 2*mib), mtime: justNow()}}})
	if res.Deferred != 0 || res.Scanned != 1 {
		t.Fatalf("result = %+v, want the unchanged file scanned normally", res)
	}
}

func TestUnrelatedDeletionStillPrunesWhileAnotherFileSettles(t *testing.T) {
	f := settleFixture(t)
	gone := "Gone (2019)/Gone (2019).mkv"
	upg := "Show/Season 1/Show S01E02 HDTV.mkv"
	f.scanSrc(&copySource{files: map[string]fileState{
		gone: {data: blob(1, 2*mib), mtime: longAgo},
		upg:  {data: blob(2, 2*mib), mtime: longAgo},
	}})
	goneID, upgID := f.mustID(gone), f.mustID(upg)

	res := f.scanSrc(&copySource{files: map[string]fileState{
		"Show/Season 1/Show S01E02 WEBDL.mkv": {data: blob(3, 2*mib), mtime: justNow()},
	}})
	if res.Removed != 1 {
		t.Fatalf("removed = %d, want the unrelated deletion pruned", res.Removed)
	}
	if f.idOf(gone) != "" || f.idOf(upg) != upgID || goneID == upgID {
		t.Fatalf("rows: gone %q, upgrade %q; want only the upgrade kept", f.idOf(gone), f.idOf(upg))
	}
}

func TestFutureMtimeIsNotDeferredForever(t *testing.T) {
	f := settleFixture(t)
	p := "Movie (2020)/Movie (2020).mkv"
	src := &copySource{files: map[string]fileState{p: {data: blob(1, 2*mib), mtime: time.Now().Add(48 * time.Hour)}}}
	res := f.scanSrc(src)
	if res.Deferred != 0 || res.Scanned != 1 || f.idOf(p) == "" {
		t.Fatalf("result = %+v; want a future-dated but stable file catalogued", res)
	}
}

// Every file deferred: nothing to ingest, classify or override, yet the scan
// must neither fail nor treat the library as empty and prune what it holds.
func TestAllFilesDeferredInAnEmptyLibrary(t *testing.T) {
	f := settleFixture(t)
	res := f.scanSrc(&copySource{files: map[string]fileState{
		"A (2020)/A (2020).mkv": {data: blob(1, 2*mib), mtime: justNow()},
	}})
	if res.Deferred != 1 || res.Scanned != 0 || res.Errors != 0 {
		t.Fatalf("result = %+v", res)
	}
}

// The guard against an unmounted disk still holds: an empty walk prunes nothing.
func TestEmptyWalkStillPrunesNothing(t *testing.T) {
	f := settleFixture(t)
	p := "Movie (2020)/Movie (2020).mkv"
	f.scanSrc(&copySource{files: map[string]fileState{p: {data: blob(1, 2*mib), mtime: longAgo}}})
	if res := f.scanSrc(&copySource{files: map[string]fileState{}}); res.Removed != 0 || f.idOf(p) == "" {
		t.Fatalf("result = %+v; want the empty walk to prune nothing", res)
	}
}

// A copy that never settles stops shielding the vanished row after the hold.
func TestVanishedRowIsNotKeptForeverByAStuckCopy(t *testing.T) {
	f := settleFixture(t)
	oldPath := "Show/Season 1/Show S01E02 HDTV.mkv"
	f.scanSrc(&copySource{files: map[string]fileState{oldPath: {data: blob(1, 2*mib), mtime: longAgo}}})
	src := &copySource{files: map[string]fileState{"Show/Season 1/Show S01E02 WEBDL.mkv": {data: blob(2, 2*mib), mtime: justNow()}}}
	f.scanSrc(src)
	f.exec(`UPDATE media_items SET carry_held_since = now() - interval '2 hours' WHERE file_path = $1`, oldPath)
	if res := f.scanSrc(src); res.Removed != 1 || f.idOf(oldPath) != "" {
		t.Fatalf("result = %+v; want the row pruned once its hold ran out", res)
	}
}

// Both files were indexed, then the older one vanished and the other was
// rewritten mid-copy: the vanished row must wait for the adoption, not be pruned.
func TestVanishedRowWithADeferredIndexedReplacementIsKept(t *testing.T) {
	f := settleFixture(t)
	hdtv := "Show/Season 1/Show S01E02 HDTV.mkv"
	web := "Show/Season 1/Show S01E02 WEB.mkv"
	f.scanSrc(&copySource{files: map[string]fileState{
		hdtv: {data: blob(1, 2*mib), mtime: longAgo},
		web:  {data: blob(2, 2*mib), mtime: longAgo},
	}})
	id := f.mustID(hdtv)
	f.watch(id, 600, true)

	src := &copySource{files: map[string]fileState{web: {data: blob(2, 3*mib), mtime: justNow()}}}
	if res := f.scanSrc(src); res.Removed != 0 || f.idOf(hdtv) != id {
		t.Fatalf("mid-copy result = %+v, old row %q; want it kept", res, f.idOf(hdtv))
	}

	src.files[web] = fileState{data: blob(2, 3*mib), mtime: longAgo}
	f.scanSrc(src)
	survivor := f.idOf(web)
	if survivor == "" {
		t.Fatal("no row for the settled file")
	}
	if n := f.count(`SELECT count(*) FROM media_items WHERE library_id = $1`, f.lib); n != 1 {
		t.Fatalf("media_items = %d, want the pair merged into 1", n)
	}
	if pos, watched, ok := f.playState(survivor); !ok || pos != 600 || !watched {
		t.Errorf("play_state = (%v, %v, present %v), want it kept", pos, watched, ok)
	}
}

// The seen row is the OLDER one: adoption merges the vanished row's state into
// it and leaves the vanished row to prune, so the hold it got while the file
// copied must not shield it.
func TestAdoptionIntoTheOlderRowClearsTheSettleHold(t *testing.T) {
	f := settleFixture(t)
	web := "Show/Season 1/Show S01E02 WEB.mkv"
	hdtv := "Show/Season 1/Show S01E02 HDTV.mkv"
	f.scanSrc(&copySource{files: map[string]fileState{web: {data: blob(2, 2*mib), mtime: longAgo}}})
	webID := f.mustID(web)
	f.scanSrc(&copySource{files: map[string]fileState{
		web:  {data: blob(2, 2*mib), mtime: longAgo},
		hdtv: {data: blob(1, 2*mib), mtime: longAgo},
	}})
	hdtvID := f.mustID(hdtv)
	f.watch(hdtvID, 600, true)

	src := &copySource{files: map[string]fileState{web: {data: blob(2, 3*mib), mtime: justNow()}}}
	if res := f.scanSrc(src); res.Removed != 0 || f.idOf(hdtv) != hdtvID {
		t.Fatalf("mid-copy result = %+v; want the vanished row kept", res)
	}
	if n := f.count(`SELECT count(*) FROM media_items WHERE id = $1 AND carry_held_since IS NOT NULL`, hdtvID); n != 1 {
		t.Fatal("the vanished row was not held while its replacement copied")
	}

	src.files[web] = fileState{data: blob(2, 3*mib), mtime: longAgo}
	f.scanSrc(src)
	if f.idOf(hdtv) != "" {
		t.Error("the vanished row survived the sweep that adopted it")
	}
	if f.idOf(web) != webID {
		t.Errorf("the older seen row %q was not the survivor", webID)
	}
	if pos, watched, ok := f.playState(webID); !ok || pos != 600 || !watched {
		t.Errorf("play_state = (%v, %v, present %v), want the merged watched state", pos, watched, ok)
	}
	if n := f.count(`SELECT count(*) FROM media_items WHERE library_id = $1 AND carry_held_since IS NOT NULL`, f.lib); n != 0 {
		t.Errorf("%d rows still held", n)
	}
}

// A failed adoption into the older row still ends up held, after the rollback.
func TestFailedAdoptionIntoTheOlderRowIsHeld(t *testing.T) {
	f := settleFixture(t)
	older := "Show/Season 1/Show S01E15 HDTV.mkv"
	younger := "Show/Season 1/Show S01E15 WEB.mkv"
	f.scanSrc(&copySource{files: map[string]fileState{older: {data: blob(54, 2*mib), mtime: longAgo}}})
	f.scanSrc(&copySource{files: map[string]fileState{
		older:   {data: blob(54, 2*mib), mtime: longAgo},
		younger: {data: blob(55, 2*mib), mtime: longAgo},
	}})
	youngerID := f.mustID(younger)
	f.watch(youngerID, 5, false)

	f.sc.identityHook = func(string) error { return errors.New("injected adoption failure") }
	// The younger row is the vanished one; the older file is the replacement.
	res := f.scanSrc(&copySource{files: map[string]fileState{older: {data: blob(54, 2*mib), mtime: longAgo}}})
	if res.Errors != 1 {
		t.Fatalf("result = %+v, want the failed adoption counted", res)
	}
	if n := f.count(`SELECT count(*) FROM media_items WHERE id = $1 AND carry_held_since IS NOT NULL`, youngerID); n != 1 {
		t.Error("the vanished row is not held after its adoption failed")
	}
	if _, _, ok := f.playState(youngerID); !ok {
		t.Error("the rolled-back merge lost the vanished row's play_state")
	}
}
