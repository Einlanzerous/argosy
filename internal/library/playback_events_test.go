package library

import (
	"bytes"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/Einlanzerous/argosy/internal/auth"
)

const eventBase = `"kind":"stall","positionSeconds":10,"durationMs":2000,"cause":"play"`

func postPlaybackEvent(h *handlers, itemID, body string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodPost, "/api/v1/items/"+itemID+"/playback-events", strings.NewReader(body))
	req.SetPathValue("itemId", itemID)
	rec := httptest.NewRecorder()
	h.reportPlaybackEvent(rec, req)
	return rec
}

// Without a bearer token the route is a 401 before the handler runs. The
// middleware rejects an empty token without touching its store.
func TestPlaybackEventRequiresAuth(t *testing.T) {
	h := &handlers{logger: testLogger()}
	mw := auth.Middleware(nil)
	req := httptest.NewRequest(http.MethodPost, "/api/v1/items/x/playback-events", strings.NewReader(`{}`))
	rec := httptest.NewRecorder()
	mw(http.HandlerFunc(h.reportPlaybackEvent)).ServeHTTP(rec, req)
	if rec.Code != http.StatusUnauthorized {
		t.Fatalf("status = %d, want 401", rec.Code)
	}
}

func TestPlaybackEventLogsStall(t *testing.T) {
	h, itemID := stowFixture(t, "film.mp4", 1024)
	var buf bytes.Buffer
	h.logger = slog.New(slog.NewTextHandler(&buf, nil))

	rec := postPlaybackEvent(h, itemID, `{"kind":"stall","positionSeconds":812.4,"durationMs":3200,"cause":"play",`+
		`"sessionId":"sess-1","bufferedAheadSeconds":41.26,"delivery":"remux"}`)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("status = %d, want 204 (body %s)", rec.Code, rec.Body.String())
	}
	out := buf.String()
	if n := strings.Count(out, "playback stall"); n != 1 {
		t.Fatalf("got %d stall lines, want exactly 1:\n%s", n, out)
	}
	for _, want := range []string{
		"item=" + itemID, "session=sess-1", "cause=play", "dur_ms=3200", "ended=true",
		"pos=812.4", "ahead_s=41.3", "delivery=remux", "device=", "account=",
	} {
		if !strings.Contains(out, want) {
			t.Errorf("log line missing %q:\n%s", want, out)
		}
	}
	// ids only: the fixture's title and path must never reach the log.
	for _, banned := range []string{"Film", "film.mp4"} {
		if strings.Contains(out, banned) {
			t.Errorf("log line leaked %q:\n%s", banned, out)
		}
	}

	// An abandoned stall says so, and optional fields collapse to "-".
	buf.Reset()
	rec = postPlaybackEvent(h, itemID, `{"kind":"stall","positionSeconds":5,"durationMs":900,"cause":"seek","ended":false}`)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("status = %d, want 204", rec.Code)
	}
	out = buf.String()
	for _, want := range []string{"cause=seek", "ended=false", "session=-", "ahead_s=-", "delivery=-"} {
		if !strings.Contains(out, want) {
			t.Errorf("log line missing %q:\n%s", want, out)
		}
	}
}

// A stall that ended in a recovery restart is logged as cut short and
// recovered, never as ended.
func TestPlaybackEventLogsRecovered(t *testing.T) {
	h, itemID := stowFixture(t, "film.mp4", 1024)
	var buf bytes.Buffer
	h.logger = slog.New(slog.NewTextHandler(&buf, nil))

	rec := postPlaybackEvent(h, itemID, `{"kind":"stall","positionSeconds":52,"durationMs":180000,"cause":"play","ended":false,"recovered":true}`)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("status = %d, want 204", rec.Code)
	}
	out := buf.String()
	for _, want := range []string{"recovered=true", "ended=false", "dur_ms=180000"} {
		if !strings.Contains(out, want) {
			t.Errorf("log line missing %q:\n%s", want, out)
		}
	}
}

func TestPlaybackEventRejectsGarbage(t *testing.T) {
	h, itemID := stowFixture(t, "film.mp4", 1024)
	var buf bytes.Buffer
	h.logger = slog.New(slog.NewTextHandler(&buf, nil))

	cases := map[string]string{
		"not json":       `nope`,
		"empty":          `{}`,
		"unknown kind":   `{"kind":"seek","positionSeconds":1,"durationMs":1,"cause":"play"}`,
		"unknown cause":  `{"kind":"stall","positionSeconds":1,"durationMs":1,"cause":"vibes"}`,
		"negative pos":   `{"kind":"stall","positionSeconds":-1,"durationMs":1,"cause":"play"}`,
		"negative dur":   `{"kind":"stall","positionSeconds":1,"durationMs":-5,"cause":"play"}`,
		"absurd dur":     `{"kind":"stall","positionSeconds":1,"durationMs":999999999999,"cause":"play"}`,
		"negative ahead": `{"kind":"stall","positionSeconds":1,"durationMs":1,"cause":"play","bufferedAheadSeconds":-2}`,
		"bad delivery":   `{"kind":"stall","positionSeconds":1,"durationMs":1,"cause":"play","delivery":"carrier-pigeon"}`,
		"bad network":    `{` + eventBase + `,"network":"carrier-pigeon"}`,
		"bad time":       `{` + eventBase + `,"occurredAt":"yesterday-ish"}`,
		"forged eventId": `{` + eventBase + `,"eventId":"a\nlevel=ERROR msg=pwned"}`,
		"forged session": `{"kind":"stall","positionSeconds":1,"durationMs":1,"cause":"play","sessionId":"a\nlevel=ERROR msg=pwned"}`,
	}
	for name, body := range cases {
		if rec := postPlaybackEvent(h, itemID, body); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: status = %d, want 400", name, rec.Code)
		}
	}

	// A well-formed event for an item nobody owns is a 404, not a log line.
	rec := postPlaybackEvent(h, "00000000-0000-0000-0000-0000000000aa",
		`{"kind":"stall","positionSeconds":1,"durationMs":1,"cause":"play"}`)
	if rec.Code != http.StatusNotFound {
		t.Errorf("unknown item: status = %d, want 404", rec.Code)
	}
	if buf.Len() != 0 {
		t.Errorf("rejected events must not log, got:\n%s", buf.String())
	}
}

// ARGY-331: a late report carries its original time and the network type, and
// the server's own receive time stays the line's timestamp.
func TestPlaybackEventLogsOriginalTimeAndNetwork(t *testing.T) {
	h, itemID := stowFixture(t, "film.mp4", 1024)
	var buf bytes.Buffer
	h.logger = slog.New(slog.NewTextHandler(&buf, nil))

	at := time.Now().Add(-10 * time.Minute).UTC().Truncate(time.Second)
	rec := postPlaybackEvent(h, itemID, `{`+eventBase+`,"network":"cellular","eventId":"ev-1","occurredAt":"`+at.Format(time.RFC3339)+`"}`)
	if rec.Code != http.StatusNoContent {
		t.Fatalf("status = %d, want 204 (body %s)", rec.Code, rec.Body.String())
	}
	out := buf.String()
	for _, want := range []string{"net=cellular", "event_at=" + at.Format(time.RFC3339), "late_s=6"} {
		if !strings.Contains(out, want) {
			t.Errorf("log line missing %q:\n%s", want, out)
		}
	}
	if !strings.Contains(out, "time=") {
		t.Errorf("the server's receive time must stay on the line:\n%s", out)
	}
}

// A client clock that is far ahead or far behind is not believed.
func TestPlaybackEventDistrustsImplausibleTime(t *testing.T) {
	h, itemID := stowFixture(t, "film.mp4", 1024)
	cases := map[string]struct{ at, want string }{
		"future": {time.Now().Add(2 * time.Hour).UTC().Format(time.RFC3339), "event_at=future"},
		"stale":  {time.Now().Add(-30 * 24 * time.Hour).UTC().Format(time.RFC3339), "event_at=stale"},
	}
	for name, c := range cases {
		var buf bytes.Buffer
		h.logger = slog.New(slog.NewTextHandler(&buf, nil))
		rec := postPlaybackEvent(h, itemID, `{`+eventBase+`,"occurredAt":"`+c.at+`"}`)
		if rec.Code != http.StatusNoContent {
			t.Fatalf("%s: status = %d, want 204", name, rec.Code)
		}
		if !strings.Contains(buf.String(), c.want) || strings.Contains(buf.String(), c.at) {
			t.Errorf("%s: want %q and not the claimed time:\n%s", name, c.want, buf.String())
		}
	}
}

// A resend after a lost response logs once; a rejected request does not use up
// its id; the same id from another account is a different event.
func TestPlaybackEventResendLogsOnce(t *testing.T) {
	h, itemID := stowFixture(t, "film.mp4", 1024)
	var buf bytes.Buffer
	h.logger = slog.New(slog.NewTextHandler(&buf, nil))
	body := `{` + eventBase + `,"eventId":"ev-resend"}`

	// Rejected first (unknown item): must not consume the id.
	if rec := postPlaybackEvent(h, "00000000-0000-0000-0000-0000000000aa", body); rec.Code != http.StatusNotFound {
		t.Fatalf("unknown item: status = %d, want 404", rec.Code)
	}
	for i := range 3 {
		if rec := postPlaybackEvent(h, itemID, body); rec.Code != http.StatusNoContent {
			t.Fatalf("send %d: status = %d, want 204", i, rec.Code)
		}
	}
	if n := strings.Count(buf.String(), "playback stall"); n != 1 {
		t.Fatalf("got %d stall lines for one event id, want 1:\n%s", n, buf.String())
	}

	// No eventId (an older client): never deduplicated.
	buf.Reset()
	for range 2 {
		postPlaybackEvent(h, itemID, `{`+eventBase+`}`)
	}
	if n := strings.Count(buf.String(), "playback stall"); n != 2 {
		t.Fatalf("got %d lines for two id-less events, want 2", n)
	}
}

// An older client's body, with none of the new fields, still logs as before.
func TestPlaybackEventOlderClientBody(t *testing.T) {
	h, itemID := stowFixture(t, "film.mp4", 1024)
	var buf bytes.Buffer
	h.logger = slog.New(slog.NewTextHandler(&buf, nil))
	if rec := postPlaybackEvent(h, itemID, `{`+eventBase+`}`); rec.Code != http.StatusNoContent {
		t.Fatalf("status = %d, want 204", rec.Code)
	}
	for _, want := range []string{"net=-", "event_at=-", "late_s=-"} {
		if !strings.Contains(buf.String(), want) {
			t.Errorf("log line missing %q:\n%s", want, buf.String())
		}
	}
}

func TestEventDedupeBoundsAndExpiry(t *testing.T) {
	var d eventDedupe
	now := time.Now()
	if !d.firstSeen("a", now) || d.firstSeen("a", now.Add(time.Hour)) {
		t.Fatal("a repeat inside the window must be refused")
	}
	if !d.firstSeen("a", now.Add(dedupeTTL+time.Minute)) {
		t.Fatal("an id past the window is new again")
	}
	for i := range dedupeCap + 500 {
		d.firstSeen("k"+strconv.Itoa(i), now)
	}
	if len(d.seen) > dedupeCap {
		t.Fatalf("seen holds %d ids, cap is %d", len(d.seen), dedupeCap)
	}
}
