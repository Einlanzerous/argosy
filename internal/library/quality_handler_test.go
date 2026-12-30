package library

import (
	"bytes"
	"encoding/json"
	"log/slog"
	"net/http"
	"slices"
	"strings"
	"testing"

	"github.com/Einlanzerous/argosy/internal/transcode"
)

// qualitySources are the shapes of title a level has to re-encode. Each one
// either remuxes or copies at auto (the second field says which), so a level
// that ignored the decision and fell through to it would be caught.
var qualitySources = []struct {
	name   string
	probe  string
	body   string // extra request fields that make auto copy this title
	height int
}{
	{"h264 mkv remuxes at auto", `{"streams":[
		{"index":0,"codec_type":"video","codec_name":"h264","height":1080,"pix_fmt":"yuv420p"},
		{"index":1,"codec_type":"audio","codec_name":"aac"},
		{"index":2,"codec_type":"subtitle","codec_name":"hdmv_pgs_subtitle"}]}`, ``, 1080},
	{"4k hevc copies when the client sends hevc", `{"streams":[
		{"index":0,"codec_type":"video","codec_name":"hevc","height":2160,"pix_fmt":"yuv420p10le"},
		{"index":1,"codec_type":"audio","codec_name":"aac"},
		{"index":2,"codec_type":"subtitle","codec_name":"hdmv_pgs_subtitle"}]}`, `"hevc":true,"hevcHardware":true,`, 2160},
	{"10-bit hevc 1080", `{"streams":[
		{"index":0,"codec_type":"video","codec_name":"hevc","height":1080,"pix_fmt":"yuv420p10le"},
		{"index":1,"codec_type":"audio","codec_name":"aac"},
		{"index":2,"codec_type":"subtitle","codec_name":"hdmv_pgs_subtitle"}]}`, `"hevc":true,"hevcHardware":true,`, 1080},
	{"direct-play mp4 (h264/aac, 720p)", `{"streams":[
		{"index":0,"codec_type":"video","codec_name":"h264","height":720,"pix_fmt":"yuv420p"},
		{"index":1,"codec_type":"audio","codec_name":"aac"},
		{"index":2,"codec_type":"subtitle","codec_name":"hdmv_pgs_subtitle"}]}`, ``, 720},
}

func TestTranscodeQualityBodyTable(t *testing.T) {
	for _, tc := range []struct {
		body string
		want transcode.Quality
		bad  bool
	}{
		{body: ``, want: transcode.QualityAuto},
		{body: `{}`, want: transcode.QualityAuto},
		{body: `hello`, want: transcode.QualityAuto},
		{body: `{"hevc":true,`, want: transcode.QualityAuto},
		{body: `{"quality":null}`, want: transcode.QualityAuto},
		{body: `{"quality":"auto"}`, want: transcode.QualityAuto},
		{body: `{"quality":"medium"}`, want: transcode.QualityMedium},
		{body: `{"quality":"low"}`, want: transcode.QualityLow},
		{body: `{"hevc":"yes","quality":"low"}`, want: transcode.QualityLow},
		{body: `{"quality":"LOW"}`, bad: true},
		{body: `{"quality":"Low"}`, bad: true},
		{body: `{"quality":""}`, bad: true},
		{body: `{"quality":"high"}`, bad: true},
		{body: `{"quality":5}`, bad: true},
		{body: `{"quality":true}`, bad: true},
		{body: `{"quality":["low"]}`, bad: true},
		{body: `{"quality":{}}`, bad: true},
		{body: `{"hevc":"yes","quality":5}`, bad: true},
	} {
		body, _, _, hintErr := decodeTranscodeBody(strings.NewReader(tc.body))
		if hintErr != "" {
			t.Errorf("%s: unexpected hint error %q", tc.body, hintErr)
			continue
		}
		got, msg := transcodeQuality(body)
		if tc.bad {
			if msg != errBadQuality {
				t.Errorf("%s: error = %q, want %q", tc.body, msg, errBadQuality)
			}
			continue
		}
		if msg != "" || got != tc.want {
			t.Errorf("%s: quality = %q, %q; want %q", tc.body, got, msg, tc.want)
		}
	}
}

func TestStartTranscodeRefusesBadQuality(t *testing.T) {
	h, be, itemID := transcodeFixture(t, hevc4KFixture)
	for _, body := range []string{
		`{"quality":"LOW"}`, `{"quality":""}`, `{"quality":"high"}`, `{"quality":5}`,
		`{"quality":true}`, `{"quality":["low"]}`, `{"quality":{}}`, `{"hevc":"yes","quality":5}`,
	} {
		rec := postTranscode(t, h, itemID, body)
		if rec.Code != http.StatusBadRequest {
			t.Errorf("%s: status = %d, want 400 (body %s)", body, rec.Code, rec.Body.String())
		}
		var e struct {
			Error string `json:"error"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &e); err != nil || e.Error != errBadQuality {
			t.Errorf("%s: error %q (%v), want the one message %q", body, rec.Body.String(), err, errBadQuality)
		}
	}
	be.mu.Lock()
	started := len(be.specs)
	be.mu.Unlock()
	if started != 0 {
		t.Errorf("%d sessions started for refused bodies; want none", started)
	}
	if got := h.tc.List(); len(got) != 0 {
		t.Errorf("%d sessions live after refused bodies", len(got))
	}
}

// TestStartTranscodeAcceptsAutoAsToday: auto, null and absent plan what main
// planned; the hints are not touched by the new field.
func TestStartTranscodeAutoUnchanged(t *testing.T) {
	for _, body := range []string{`{"hevc":true}`, `{"hevc":true,"quality":"auto"}`, `{"hevc":true,"quality":null}`} {
		h, be, itemID := transcodeFixture(t, hevc4KFixture)
		rec := postTranscode(t, h, itemID, body)
		if rec.Code != http.StatusAccepted {
			t.Fatalf("%s: status = %d (body %s)", body, rec.Code, rec.Body.String())
		}
		spec := be.await(t)
		if spec.Method != transcode.MethodRemux || spec.VideoCodec != transcode.CodecHEVC {
			t.Errorf("%s: method/codec = %s/%s, want the copy auto has always planned", body, spec.Method, spec.VideoCodec)
		}
		if spec.Quality.IsLevel() {
			t.Errorf("%s: spec carries level %q", body, spec.Quality)
		}
	}
}

// TestStartTranscodeLevelAlwaysReencodes: for every kind of source, with and
// without a burn-in subtitle, a level plans a transcode to H.264 at its one
// rung, and min/maxHeight are validated but do not shape it.
func TestStartTranscodeLevelAlwaysReencodes(t *testing.T) {
	for _, src := range qualitySources {
		for _, lv := range []struct {
			q     string
			rungs func(h int) []int
		}{
			{"medium", func(h int) []int { return []int{min(h, 720)} }},
			{"low", func(int) []int { return []int{360} }},
		} {
			for _, burn := range []bool{false, true} {
				name := src.name + "/" + lv.q
				body := `{` + src.body + `"quality":"` + lv.q + `"`
				if burn {
					name += "/burn-in"
					body += `,"burnInSubtitle":"burn:2"`
				}
				body += `}`
				t.Run(name, func(t *testing.T) {
					h, be, itemID := transcodeFixture(t, src.probe)
					rec := postTranscode(t, h, itemID, body)
					if rec.Code != http.StatusAccepted {
						t.Fatalf("status = %d, want 202 (body %s)", rec.Code, rec.Body.String())
					}
					spec := be.await(t)
					if spec.Method != transcode.MethodTranscode || spec.VideoCodec != transcode.CodecH264 {
						t.Errorf("method/codec = %s/%s, want transcode/h264", spec.Method, spec.VideoCodec)
					}
					if spec.Quality != transcode.Quality(lv.q) {
						t.Errorf("spec quality = %q, want %q", spec.Quality, lv.q)
					}
					if burn && spec.BurnInSubtitle != 2 {
						t.Errorf("burn-in = %d, want 2", spec.BurnInSubtitle)
					}
					var resp struct {
						ID    string `json:"id"`
						Rungs []int  `json:"rungs"`
					}
					if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
						t.Fatal(err)
					}
					if want := lv.rungs(src.height); !slices.Equal(resp.Rungs, want) {
						t.Errorf("response rungs = %v, want %v", resp.Rungs, want)
					}
				})
			}
		}
	}
}

// TestStartTranscodeLevelHintsValidatedNotApplied: the same 400s as ever for a
// bad hint, but a valid hint neither shapes the level nor splits its session.
func TestStartTranscodeLevelHintsValidatedNotApplied(t *testing.T) {
	h, _, itemID := transcodeFixture(t, hevc4KFixture)

	for _, body := range []string{
		`{"quality":"low","minHeight":0}`,
		`{"quality":"low","maxHeight":"abc"}`,
		`{"quality":"medium","minHeight":1080,"maxHeight":720}`,
	} {
		if rec := postTranscode(t, h, itemID, body); rec.Code != http.StatusBadRequest {
			t.Errorf("%s: status = %d, want 400", body, rec.Code)
		}
	}

	start := func(body string) (id string, rungs []int) {
		t.Helper()
		rec := postTranscode(t, h, itemID, body)
		if rec.Code != http.StatusAccepted {
			t.Fatalf("%s: status = %d (body %s)", body, rec.Code, rec.Body.String())
		}
		var resp struct {
			ID    string `json:"id"`
			Rungs []int  `json:"rungs"`
		}
		if err := json.Unmarshal(rec.Body.Bytes(), &resp); err != nil {
			t.Fatal(err)
		}
		return resp.ID, resp.Rungs
	}
	plain, rungs := start(`{"quality":"low"}`)
	hinted, hintedRungs := start(`{"quality":"low","minHeight":2160,"maxHeight":2160}`)
	if plain != hinted {
		t.Errorf("a hinted and an unhinted Low start returned different sessions: %s, %s", plain, hinted)
	}
	if !slices.Equal(rungs, []int{360}) || !slices.Equal(hintedRungs, []int{360}) {
		t.Errorf("rungs = %v / %v, want [360] both", rungs, hintedRungs)
	}
	// The levels of one request are three different sessions.
	auto, _ := start(`{}`)
	medium, _ := start(`{"quality":"medium"}`)
	if auto == plain || auto == medium || plain == medium {
		t.Errorf("auto %s, medium %s and low %s must be three sessions", auto, medium, plain)
	}
}

// TestStartTranscodeDecisionLogCarriesQuality: auto adds exactly one field,
// quality=auto; a level reads as itself, with its rung in rungs=.
func TestStartTranscodeDecisionLogCarriesQuality(t *testing.T) {
	h, _, itemID := transcodeFixture(t, hevc4KFixture)
	var buf bytes.Buffer
	h.logger = slog.New(slog.NewTextHandler(&buf, nil))

	for _, tc := range []struct {
		body string
		want []string
	}{
		{`{"hevc":true}`, []string{"quality=auto", "method=remux", "rungs=copy"}},
		{`{"quality":"low"}`, []string{"quality=low", "method=transcode", "codec=h264", "rungs=360"}},
		{`{"quality":"medium","hevc":true}`, []string{"quality=medium", "method=transcode", "rungs=720"}},
	} {
		buf.Reset()
		if rec := postTranscode(t, h, itemID, tc.body); rec.Code != http.StatusAccepted {
			t.Fatalf("%s: status = %d", tc.body, rec.Code)
		}
		line := ""
		for _, l := range strings.Split(buf.String(), "\n") {
			if strings.Contains(l, "transcode decision") {
				line = l
			}
		}
		for _, want := range tc.want {
			if !strings.Contains(line, want) {
				t.Errorf("%s: decision line missing %q: %s", tc.body, want, line)
			}
		}
	}
}
