package library

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/Einlanzerous/argosy/internal/transcode"
)

func testLogger() *slog.Logger { return slog.New(slog.NewTextHandler(io.Discard, nil)) }

// hevcMaster is what ffmpeg writes for an HEVC variant, malformed constraint
// byte and all. See transcode.NormalizePlaylist (ARGY-174).
const hevcMaster = `#EXTM3U
#EXT-X-VERSION:7
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="group_aud",NAME="audio_1",DEFAULT=YES,LANGUAGE="ja",URI="stream_1.m3u8"
#EXT-X-STREAM-INF:BANDWIDTH=8940800,RESOLUTION=1920x1080,CODECS="hvc1.1.4.L120.B01,mp4a.40.2",AUDIO="group_aud"
stream_0.m3u8
`

// writeBackend drops a fixed set of files into the session's output dir, the
// way a real encode would, and returns.
type writeBackend struct{ files map[string]string }

func (writeBackend) Name() string { return "write" }

func (b writeBackend) Run(_ context.Context, spec transcode.Spec, _ func(transcode.Progress)) error {
	for name, body := range b.files {
		if err := os.WriteFile(filepath.Join(spec.OutputDir, name), []byte(body), 0o644); err != nil {
			return err
		}
	}
	return nil
}

// transcodeSessionFor starts a session the returned request will be allowed to
// read. The request carries no auth session, so accountOf resolves the zero
// account — deriving the session's owner from the same function the handler
// uses keeps the two in step without standing up a database.
func transcodeSessionFor(t *testing.T, be transcode.Backend, files ...string) (*handlers, transcode.Session) {
	t.Helper()
	m := transcode.NewManager(be, t.TempDir(), time.Minute, 4, testLogger())
	sess, err := m.Start(transcode.StartRequest{
		ItemID:    "item-1",
		AccountID: accountOf(httptest.NewRequest(http.MethodGet, "/", nil)),
		Source:    "/x/y.mkv",
		Encoder:   transcode.EncoderSoftware,
	})
	if err != nil {
		t.Fatalf("start session: %v", err)
	}
	t.Cleanup(func() { m.Stop(sess.ID) })

	// The backend runs in a goroutine; wait for what this test needs.
	for _, name := range files {
		path := filepath.Join(sess.OutputDir, name)
		var ok bool
		for i := 0; i < 100 && !ok; i++ {
			if _, err := os.Stat(path); err == nil {
				ok = true
				break
			}
			time.Sleep(10 * time.Millisecond)
		}
		if !ok {
			t.Fatalf("backend never wrote %s", name)
		}
	}
	return &handlers{tc: m, logger: testLogger()}, sess
}

func getTranscodeFile(h *handlers, sess transcode.Session, name string) *httptest.ResponseRecorder {
	req := httptest.NewRequest(http.MethodGet, "/api/v1/transcode/"+sess.ID+"/"+name, nil)
	req.SetPathValue("sessionId", sess.ID)
	req.SetPathValue("file", name)
	rec := httptest.NewRecorder()
	h.fileTranscode(rec, req)
	return rec
}

// TestFileTranscodeNormalizesServedPlaylist is the wiring guard for ARGY-174:
// the rewrite has to be in the response path, not merely available. Asserting
// on NormalizePlaylist directly would keep passing if the call site were
// dropped, which is precisely how this bug reached production.
func TestFileTranscodeNormalizesServedPlaylist(t *testing.T) {
	h, sess := transcodeSessionFor(t,
		writeBackend{files: map[string]string{transcode.PlaylistName: hevcMaster}},
		transcode.PlaylistName)

	rec := getTranscodeFile(h, sess, transcode.PlaylistName)
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", rec.Code)
	}
	body := rec.Body.String()
	if strings.Contains(body, ".B01") {
		t.Errorf("served playlist still carries the malformed constraint byte:\n%s", body)
	}
	if !strings.Contains(body, `CODECS="hvc1.1.4.L120.B0,mp4a.40.2"`) {
		t.Errorf("served playlist missing the normalized codec string:\n%s", body)
	}

	// ffmpeg's own output is left alone; only what goes out is rewritten.
	onDisk, err := os.ReadFile(filepath.Join(sess.OutputDir, transcode.PlaylistName))
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(onDisk), ".B01") {
		t.Errorf("the on-disk playlist was modified:\n%s", onDisk)
	}
}

// TestFileTranscodeRecordsWhatWasServed pins the ordering the stall signal
// depends on: only artifacts that actually went out count. Marking on entry
// would score the 503 a client gets while the manifest is still being written
// as "served", and the signal reads backwards on exactly the failure it exists
// to name.
func TestFileTranscodeRecordsWhatWasServed(t *testing.T) {
	t.Run("503 while the manifest is unwritten", func(t *testing.T) {
		h, sess := transcodeSessionFor(t, writeBackend{})

		if rec := getTranscodeFile(h, sess, transcode.PlaylistName); rec.Code != http.StatusServiceUnavailable {
			t.Fatalf("status = %d, want 503", rec.Code)
		}
		snap, _ := h.tc.Get(sess.ID)
		if snap.ServedPlaylist {
			t.Error("a 503 was recorded as a served playlist")
		}
	})

	t.Run("404 for a missing segment", func(t *testing.T) {
		h, sess := transcodeSessionFor(t,
			writeBackend{files: map[string]string{transcode.PlaylistName: hevcMaster}},
			transcode.PlaylistName)

		if rec := getTranscodeFile(h, sess, "stream_0_00000.m4s"); rec.Code != http.StatusNotFound {
			t.Fatalf("status = %d, want 404", rec.Code)
		}
		snap, _ := h.tc.Get(sess.ID)
		if snap.ServedSegment {
			t.Error("a 404 was recorded as a served segment")
		}
	})

	t.Run("successful fetches", func(t *testing.T) {
		h, sess := transcodeSessionFor(t, writeBackend{files: map[string]string{
			transcode.PlaylistName: hevcMaster,
			"stream_0_00000.m4s":   "segment-bytes",
		}}, transcode.PlaylistName, "stream_0_00000.m4s")

		if rec := getTranscodeFile(h, sess, transcode.PlaylistName); rec.Code != http.StatusOK {
			t.Fatalf("playlist status = %d, want 200", rec.Code)
		}
		if snap, _ := h.tc.Get(sess.ID); !snap.ServedPlaylist || snap.ServedSegment {
			t.Errorf("after the playlist: ServedPlaylist=%v ServedSegment=%v, want true/false",
				snap.ServedPlaylist, snap.ServedSegment)
		}
		if rec := getTranscodeFile(h, sess, "stream_0_00000.m4s"); rec.Code != http.StatusOK {
			t.Fatalf("segment status = %d, want 200", rec.Code)
		}
		if snap, _ := h.tc.Get(sess.ID); !snap.ServedSegment {
			t.Error("a served segment was not recorded")
		}
	})
}

// eventMedia is a media playlist mid-encode, as ffmpeg writes it: `event` type,
// no ENDLIST yet, no EXT-X-START. See transcode.NormalizePlaylist (ARGY-228).
const eventMedia = `#EXTM3U
#EXT-X-VERSION:7
#EXT-X-TARGETDURATION:4
#EXT-X-MEDIA-SEQUENCE:0
#EXT-X-PLAYLIST-TYPE:EVENT
#EXT-X-INDEPENDENT-SEGMENTS
#EXT-X-MAP:URI="init_0.mp4"
#EXTINF:4.000000,
stream_0_00000.m4s
#EXTINF:4.000000,
stream_0_00001.m4s
`

// TestFileTranscodeServesPinnedMediaPlaylist is the wiring guard for ARGY-228,
// after the pattern of the ARGY-174 one above: the start pin has to reach the
// bytes a client receives for a *variant* playlist, which is the one ExoPlayer
// reads it from — the master path is already covered, and a pin that only ever
// landed there would leave the Android TV exactly where it was.
func TestFileTranscodeServesPinnedMediaPlaylist(t *testing.T) {
	h, sess := transcodeSessionFor(t,
		writeBackend{files: map[string]string{
			transcode.PlaylistName: hevcMaster,
			"stream_0.m3u8":        eventMedia,
		}},
		transcode.PlaylistName, "stream_0.m3u8")

	rec := getTranscodeFile(h, sess, "stream_0.m3u8")
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want 200", rec.Code)
	}
	body := rec.Body.String()
	const pinned = "#EXTM3U\n#EXT-X-START:TIME-OFFSET=0,PRECISE=YES\n"
	if !strings.HasPrefix(body, pinned) {
		t.Errorf("served variant playlist is not pinned to the top:\n%s", body)
	}
	if n := strings.Count(body, "#EXT-X-START"); n != 1 {
		t.Errorf("served variant playlist declares %d starts, want 1:\n%s", n, body)
	}
	if got := getTranscodeFile(h, sess, transcode.PlaylistName).Body.String(); strings.Contains(got, "#EXT-X-START") {
		t.Errorf("master playlist must not carry the pin:\n%s", got)
	}

	// ffmpeg's own output is left alone; only what goes out is rewritten.
	onDisk, err := os.ReadFile(filepath.Join(sess.OutputDir, "stream_0.m3u8"))
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(onDisk), "#EXT-X-START") {
		t.Errorf("the on-disk playlist was modified:\n%s", onDisk)
	}
}

// TestToAPISessionCarriesRungs: the planned rung set reaches the client, so a
// player without a track-switch signal can stamp a single-rung session from
// the start response (ARGY-282). A remux plans no rungs and the key stays off
// the wire, leaving the player's own size — right on a copy — in charge.
func TestToAPISessionCarriesRungs(t *testing.T) {
	m := transcode.NewManager(writeBackend{}, t.TempDir(), time.Minute, 4, testLogger())

	// A TV-shaped request: min=max=display height pins the ladder to one rung.
	tv, err := m.Start(transcode.StartRequest{
		ItemID: "item-1", Source: "/x/y.mkv", Encoder: transcode.EncoderSoftware,
		Method: transcode.MethodTranscode, VideoCodec: transcode.CodecH264,
		SourceHeight: 1080, MinRungHeight: 1080, MaxRungHeight: 1080,
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { m.Stop(tv.ID) })
	got := toAPISession(tv)
	if got.Rungs == nil || !slices.Equal(*got.Rungs, []int{1080}) {
		t.Fatalf("TV-shaped session rungs = %v, want [1080]", got.Rungs)
	}
	body, err := json.Marshal(got)
	if err != nil {
		t.Fatal(err)
	}
	if !strings.Contains(string(body), `"rungs":[1080]`) {
		t.Errorf("wire form lacks the rung set: %s", body)
	}

	// A phone with no hints gets the whole ladder, widest first.
	phone, err := m.Start(transcode.StartRequest{
		ItemID: "item-2", Source: "/x/z.mkv", Encoder: transcode.EncoderSoftware,
		Method: transcode.MethodTranscode, VideoCodec: transcode.CodecH264, SourceHeight: 1080,
	})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { m.Stop(phone.ID) })
	if got := toAPISession(phone); got.Rungs == nil || !slices.Equal(*got.Rungs, []int{1080, 720, 480}) {
		t.Errorf("unhinted session rungs = %v, want [1080 720 480]", got.Rungs)
	}

	// A remux copies the one variant there is: no rungs, no key.
	remux := toAPISession(transcode.Session{ID: "copy", Method: transcode.MethodRemux})
	if remux.Rungs != nil {
		t.Errorf("remux rungs = %v, want nil", *remux.Rungs)
	}
	body, err = json.Marshal(remux)
	if err != nil {
		t.Fatal(err)
	}
	if strings.Contains(string(body), `"rungs"`) {
		t.Errorf("remux wire form carries a rungs key: %s", body)
	}
}

// TestFileTranscodeWarnsOnRefetchLoop is the wiring guard for ARGY-355's log
// line: the manager counts, but the handler is what writes the WARN, with the
// size of the file it served. One line at the threshold, none before it, none
// after it.
func TestFileTranscodeWarnsOnRefetchLoop(t *testing.T) {
	const seg = "stream_00002.m4s"
	h, sess := transcodeSessionFor(t,
		writeBackend{files: map[string]string{seg: "0123456789", "stream_00003.m4s": "x"}},
		seg, "stream_00003.m4s")
	var logs bytes.Buffer
	h.logger = slog.New(slog.NewTextHandler(&logs, nil))

	for i := 1; i < transcode.SegmentRefetchLoopThreshold; i++ {
		if rec := getTranscodeFile(h, sess, seg); rec.Code != http.StatusOK {
			t.Fatalf("serve %d: status = %d", i, rec.Code)
		}
	}
	if strings.Contains(logs.String(), "segment refetch loop") {
		t.Fatalf("warned after %d serves: %s", transcode.SegmentRefetchLoopThreshold-1, logs.String())
	}
	for range 5 {
		getTranscodeFile(h, sess, seg)
	}
	out := logs.String()
	if n := strings.Count(out, "segment refetch loop"); n != 1 {
		t.Fatalf("got %d refetch-loop lines, want exactly 1: %s", n, out)
	}
	for _, want := range []string{"level=WARN", "session=" + sess.ID, "file=" + seg, "bytes=10", "count=30", "device="} {
		if !strings.Contains(out, want) {
			t.Errorf("refetch-loop line lacks %q: %s", want, out)
		}
	}
}
