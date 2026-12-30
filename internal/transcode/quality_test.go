package transcode

import (
	"context"
	"errors"
	"slices"
	"strings"
	"sync"
	"testing"
	"time"
)

func TestParseQuality(t *testing.T) {
	for in, want := range map[string]Quality{"auto": QualityAuto, "medium": QualityMedium, "low": QualityLow} {
		if got, ok := ParseQuality(in); !ok || got != want {
			t.Errorf("ParseQuality(%q) = %q, %v; want %q, true", in, got, ok, want)
		}
	}
	for _, in := range []string{"", "LOW", "Low", " low", "low ", "high", "5", "true", "[\"low\"]", "{}"} {
		if got, ok := ParseQuality(in); ok {
			t.Errorf("ParseQuality(%q) = %q, true; want a refusal", in, got)
		}
	}
}

// TestLevelRung pins the one resolver behind the args builder, PlannedRungs and
// the hardware fallback: the rows of the plan's Rungs criterion.
func TestLevelRung(t *testing.T) {
	for _, tc := range []struct {
		name   string
		height int
		q      Quality
		want   rung
	}{
		{"2160 medium", 2160, QualityMedium, rung{720, "3M", "3200k", "6M"}},
		{"1080 medium", 1080, QualityMedium, rung{720, "3M", "3200k", "6M"}},
		{"720 medium", 720, QualityMedium, rung{720, "3M", "3200k", "6M"}},
		{"2160 low", 2160, QualityLow, rung{360, "700k", "750k", "1400k"}},
		{"1080 low", 1080, QualityLow, rung{360, "700k", "750k", "1400k"}},
		// The existing ladder step, never 600 at 3M.
		{"600 medium", 600, QualityMedium, rung{480, "1500k", "1600k", "3M"}},
		{"400 medium", 400, QualityMedium, rung{400, "1500k", "1600k", "3M"}},
		{"240 low", 240, QualityLow, rung{240, "700k", "750k", "1400k"}},
		{"360 low", 360, QualityLow, rung{360, "700k", "750k", "1400k"}},
		// An odd height rounds down: scale=-2:h evens only the width.
		{"359 low", 359, QualityLow, rung{358, "700k", "750k", "1400k"}},
		{"401 medium", 401, QualityMedium, rung{400, "1500k", "1600k", "3M"}},
		{"unknown medium", 0, QualityMedium, rung{720, "3M", "3200k", "6M"}},
		{"unknown low", 0, QualityLow, rung{360, "700k", "750k", "1400k"}},
	} {
		if got := levelRung(tc.height, tc.q); got != tc.want {
			t.Errorf("%s: levelRung = %+v, want %+v", tc.name, got, tc.want)
		}
	}
}

// TestResolveRungsAutoIsBoundedRungs: auto goes through the resolver unchanged,
// for the same inputs boundedRungs takes.
func TestResolveRungsAutoIsBoundedRungs(t *testing.T) {
	for _, q := range []Quality{"", QualityAuto} {
		for _, h := range []int{0, 240, 720, 1080, 2160} {
			for _, codec := range []string{CodecH264, CodecHEVC} {
				for _, hints := range [][2]int{{0, 0}, {720, 720}, {0, 720}, {1080, 0}} {
					got := resolveRungs(h, codec, hints[0], hints[1], q)
					want := boundedRungs(h, codec, hints[0], hints[1])
					if !slices.Equal(got, want) {
						t.Errorf("resolveRungs(%d, %s, %v, %q) = %v, want %v", h, codec, hints, q, got, want)
					}
				}
			}
		}
	}
}

func levelReq(q Quality) StartRequest {
	r := goldenUnhinted
	r.Method = MethodTranscode
	r.SourceHeight = 2160
	r.Quality = q
	return r
}

func TestPlannedRungsLevel(t *testing.T) {
	for _, tc := range []struct {
		name string
		req  StartRequest
		want []int
	}{
		{"medium", levelReq(QualityMedium), []int{720}},
		{"low", levelReq(QualityLow), []int{360}},
		{"auto 4k h264", levelReq(QualityAuto), []int{1080, 720, 480}},
	} {
		if got := PlannedRungs(tc.req); !slices.Equal(got, tc.want) {
			t.Errorf("%s: PlannedRungs = %v, want %v", tc.name, got, tc.want)
		}
	}
	// A level never remuxes, even if the caller says so; an auto remux is still a copy.
	remux := levelReq(QualityLow)
	remux.Method, remux.VideoCodec = MethodRemux, CodecHEVC
	if got := PlannedRungs(remux); !slices.Equal(got, []int{360}) {
		t.Errorf("a level asked to remux plans %v, want [360]", got)
	}
	remux.Quality = QualityAuto
	if got := PlannedRungs(remux); got != nil {
		t.Errorf("an auto remux plans %v, want nil", got)
	}
	// Hints do not shape a level.
	hinted := levelReq(QualityMedium)
	hinted.MinRungHeight, hinted.MaxRungHeight = 2160, 2160
	if got := PlannedRungs(hinted); !slices.Equal(got, []int{720}) {
		t.Errorf("hinted medium plans %v, want [720]", got)
	}
}

func TestSessionIDQuality(t *testing.T) {
	auto, medium, low := sessionID(levelReq(QualityAuto)), sessionID(levelReq(QualityMedium)), sessionID(levelReq(QualityLow))
	if auto == medium || auto == low || medium == low {
		t.Fatalf("auto, medium and low must all differ: %s %s %s", auto, medium, low)
	}
	// Absent and explicit auto are one key, the pre-level key.
	if sessionID(levelReq("")) != auto {
		t.Error("an empty quality and auto derive different ids")
	}
	for _, q := range []Quality{QualityMedium, QualityLow} {
		plain := sessionID(levelReq(q))
		for _, hints := range [][2]int{{720, 720}, {2160, 2160}, {0, 480}, {1080, 0}} {
			r := levelReq(q)
			r.MinRungHeight, r.MaxRungHeight = hints[0], hints[1]
			if sessionID(r) != plain {
				t.Errorf("%s with hints %v derives a different id from the unhinted level", q, hints)
			}
		}
		// A level is always an H.264 transcode, so what the caller says about the
		// method and codec does not split it.
		r := levelReq(q)
		r.Method, r.VideoCodec = MethodRemux, CodecHEVC
		if sessionID(r) != plain {
			t.Errorf("%s asked to remux as HEVC derives a different id from the plain level", q)
		}
	}
}

// levelBackend records every Spec and fails the first run of a hardware encoder
// before any segment exists, so the software fallback runs.
type levelBackend struct {
	mu     sync.Mutex
	specs  []Spec
	failHW bool
}

func (*levelBackend) Name() string { return "level" }

func (b *levelBackend) Run(ctx context.Context, spec Spec, _ func(Progress)) error {
	b.mu.Lock()
	b.specs = append(b.specs, spec)
	b.mu.Unlock()
	if b.failHW && isHardwareEncoder(spec.Encoder) {
		return errors.New("no device")
	}
	<-ctx.Done()
	return ctx.Err()
}

func (b *levelBackend) waitSpecs(t *testing.T, n int) []Spec {
	t.Helper()
	for range 300 {
		b.mu.Lock()
		got := slices.Clone(b.specs)
		b.mu.Unlock()
		if len(got) >= n {
			return got
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatalf("backend never ran %d times", n)
	return nil
}

func TestStartLevelSession(t *testing.T) {
	be := &levelBackend{}
	m := NewManager(be, t.TempDir(), time.Minute, 4, discardLogger())
	t.Cleanup(m.shutdown)

	req := levelReq(QualityLow)
	req.Method, req.VideoCodec = MethodRemux, CodecHEVC // a level overrides both
	req.MinRungHeight, req.MaxRungHeight = 2160, 2160
	sess, err := m.Start(req)
	if err != nil {
		t.Fatal(err)
	}
	if sess.Method != MethodTranscode || !slices.Equal(sess.Rungs, []int{360}) {
		t.Errorf("session = method %s rungs %v, want transcode [360]", sess.Method, sess.Rungs)
	}
	spec := be.waitSpecs(t, 1)[0]
	if spec.Quality != QualityLow || spec.Method != MethodTranscode || spec.VideoCodec != CodecH264 {
		t.Errorf("spec = quality %q method %s codec %s, want low transcode h264", spec.Quality, spec.Method, spec.VideoCodec)
	}
	// Joining the same level, with different hints, is the same session.
	req.MinRungHeight, req.MaxRungHeight = 0, 0
	again, err := m.Start(req)
	if err != nil || again.ID != sess.ID {
		t.Errorf("second start = %q, %v; want to join %q", again.ID, err, sess.ID)
	}
}

// TestLevelSurvivesHardwareFallback: after a hardware-to-software fallback the
// session still encodes, and reports, the level's rung.
func TestLevelSurvivesHardwareFallback(t *testing.T) {
	be := &levelBackend{failHW: true}
	m := NewManager(be, t.TempDir(), time.Minute, 4, discardLogger())
	t.Cleanup(m.shutdown)

	req := levelReq(QualityMedium)
	req.Encoder = EncoderVAAPI
	sess, err := m.Start(req)
	if err != nil {
		t.Fatal(err)
	}
	specs := be.waitSpecs(t, 2)
	if specs[1].Encoder != EncoderSoftware || specs[1].Quality != QualityMedium {
		t.Fatalf("fallback spec = encoder %s quality %q, want software medium", specs[1].Encoder, specs[1].Quality)
	}
	if got := rungHeights(resolveRungs(specs[1].SourceHeight, specs[1].VideoCodec, specs[1].MinRungHeight, specs[1].MaxRungHeight, specs[1].Quality)); !slices.Equal(got, []int{720}) {
		t.Errorf("fallback encodes %v, want [720]", got)
	}
	var live Session
	for range 100 {
		live, _ = m.Get(sess.ID)
		if live.Encoder == EncoderSoftware {
			break
		}
		time.Sleep(10 * time.Millisecond)
	}
	if !slices.Equal(live.Rungs, []int{720}) {
		t.Errorf("session reports rungs %v after the fallback, want [720]", live.Rungs)
	}
}

// ---- arguments ----

var (
	lvlOneTrack = []AudioTrack{{Index: 0, Language: "en", Default: true}}
	lvlTwoTrack = []AudioTrack{{Index: 0, Language: "en", Default: true}, {Index: 1, Language: "ja"}}

	// singleTail is singleOutputTail written out: a bare media playlist.
	singleTail = []string{
		"-f", "hls", "-hls_time", "4", "-hls_playlist_type", "event",
		"-hls_segment_type", "fmp4", "-hls_flags", "independent_segments",
		"-hls_fmp4_init_filename", "init.mp4",
		"-hls_segment_filename", "stream_%05d.m4s",
		"-progress", "pipe:1",
		"index.m3u8",
	}
)

func levelSpec(q Quality, tracks []AudioTrack) Spec {
	return Spec{Source: "in.mkv", SourceHeight: 1080, Method: MethodTranscode, VideoCodec: CodecH264,
		AudioTracks: tracks, Quality: q}
}

func cat(parts ...[]string) []string {
	var out []string
	for _, p := range parts {
		out = append(out, p...)
	}
	return out
}

// TestLevelArgsVAAPIPinned pins the complete Low and Medium argument lists for
// the encoder production uses. The hardware check on the dev stack runs exactly
// these (ARGY-235); a change here is a change to what was measured.
func TestLevelArgsVAAPIPinned(t *testing.T) {
	head := []string{"-nostdin", "-hide_banner", "-loglevel", "error", "-vaapi_device", "/dev/dri/renderD128", "-i", "in.mkv", "-map", "0:v:0", "-map", "0:a:0?"}
	low := cat(head, []string{
		"-vf", "scale=-2:360,format=nv12,hwupload",
		"-c:v", "h264_vaapi", "-g", "48",
		"-b:v", "700k", "-maxrate", "750k", "-bufsize", "1400k",
		"-c:a", "aac", "-b:a", "64k", "-ac", "2",
	}, singleTail)
	medium := cat(head, []string{
		"-vf", "scale=-2:720,format=nv12,hwupload",
		"-c:v", "h264_vaapi", "-g", "48",
		"-b:v", "3M", "-maxrate", "3200k", "-bufsize", "6M",
		"-c:a", "aac", "-b:a", "128k", "-ac", "2",
	}, singleTail)
	for _, tc := range []struct {
		name string
		q    Quality
		want []string
	}{{"low", QualityLow, low}, {"medium", QualityMedium, medium}} {
		spec := levelSpec(tc.q, lvlOneTrack)
		spec.Encoder = EncoderVAAPI
		if got := buildArgs(spec); !slices.Equal(got, tc.want) {
			t.Errorf("%s vaapi args\n got: %q\nwant: %q", tc.name, got, tc.want)
		}
	}
}

func TestLevelArgsSoftware(t *testing.T) {
	for _, tc := range []struct {
		q        Quality
		scale    string
		bv       []string
		audioBit string
	}{
		{QualityLow, "scale=-2:360,format=nv12", []string{"-b:v", "700k", "-maxrate", "750k", "-bufsize", "1400k"}, "64k"},
		{QualityMedium, "scale=-2:720,format=nv12", []string{"-b:v", "3M", "-maxrate", "3200k", "-bufsize", "6M"}, "128k"},
	} {
		t.Run(string(tc.q), func(t *testing.T) {
			// Zero and one listed audio track: a bare media playlist, optional audio map.
			for _, tracks := range [][]AudioTrack{nil, lvlOneTrack} {
				args := buildArgs(levelSpec(tc.q, tracks))
				joined := " " + strings.Join(args, " ") + " "
				for _, want := range []string{" -map 0:v:0 ", " -map 0:a:0? ", " -vf " + tc.scale + " ", " -c:v libx264 ",
					" " + strings.Join(tc.bv, " ") + " ", " -b:a " + tc.audioBit + " "} {
					if !strings.Contains(joined, want) {
						t.Errorf("%d tracks: args missing %q:\n%s", len(tracks), want, joined)
					}
				}
				if !slices.Equal(args[len(args)-len(singleTail):], singleTail) {
					t.Errorf("%d tracks: a level should end in the bare media playlist tail: %q", len(tracks), args)
				}
				if strings.Contains(joined, " -master_pl_name ") || strings.Contains(joined, " -map 0:a:0 ") {
					t.Errorf("%d tracks: unexpected master playlist or unconditional audio map: %s", len(tracks), joined)
				}
			}
			// Two or more: a master with exactly one video variant and the audio group.
			args := buildArgs(levelSpec(tc.q, lvlTwoTrack))
			joined := strings.Join(args, " ")
			for _, want := range []string{"-master_pl_name index.m3u8", "-var_stream_map v:0,agroup:aud a:0,agroup:aud,language:en,default:yes a:1,agroup:aud,language:ja",
				"-map 0:a:0 -map 0:a:1", "-b:a " + tc.audioBit} {
				if !strings.Contains(joined, want) {
					t.Errorf("two tracks: args missing %q:\n%s", want, joined)
				}
			}
			if strings.Contains(joined, "split=") {
				t.Errorf("two tracks: a level must be one video rung: %s", joined)
			}
		})
	}
}

// TestLevelArgsBurnInOverlayBeforeScale: the subtitle is composited at source
// resolution and the scale follows it, so captions stay in proportion.
func TestLevelArgsBurnInOverlayBeforeScale(t *testing.T) {
	spec := levelSpec(QualityLow, lvlOneTrack)
	spec.BurnInSubtitle = 3
	args := buildArgs(spec)
	i := slices.Index(args, "-filter_complex")
	if i < 0 {
		t.Fatalf("no -filter_complex: %q", args)
	}
	if want := "[0:v:0][0:3]overlay,scale=-2:360,format=nv12[vout]"; args[i+1] != want {
		t.Errorf("filter_complex = %q, want %q", args[i+1], want)
	}
	if !slices.Contains(args, "[vout]") || !slices.Equal(args[len(args)-len(singleTail):], singleTail) {
		t.Errorf("burn-in level should map [vout] and end in the bare tail: %q", args)
	}
}

// TestLevelIgnoresCodecAndHints: a spec that says HEVC or carries hints still
// builds the one H.264 rung.
func TestLevelIgnoresCodecAndHints(t *testing.T) {
	spec := levelSpec(QualityMedium, lvlOneTrack)
	spec.VideoCodec = CodecHEVC
	spec.MinRungHeight, spec.MaxRungHeight = 2160, 2160
	spec.SourceHeight = 2160
	want := buildArgs(levelSpec(QualityMedium, lvlOneTrack))
	if got := buildArgs(spec); !slices.Equal(got, want) {
		t.Errorf("hevc/hinted level differs from the plain level:\n got: %q\nwant: %q", got, want)
	}
}

// TestAutoQualityArgsMatchGoldens: an explicit auto is the same as no quality,
// for every shape pinned from main.
func TestAutoQualityArgsMatchGoldens(t *testing.T) {
	for _, tc := range autoArgGoldens {
		spec := tc.spec
		spec.Quality = QualityAuto
		if got := buildArgs(spec); !slices.Equal(got, tc.want) {
			t.Errorf("%s with quality=auto drifted from main\n got: %q\nwant: %q", tc.name, got, tc.want)
		}
	}
}

// TestNonLevelBuildersKeep128k: the remux, ladder and offline-package builders
// carry the audio bitrate they always did.
func TestNonLevelBuildersKeep128k(t *testing.T) {
	ladderArgs := buildArgs(Spec{Source: "in.mkv", SourceHeight: 1080, Method: MethodTranscode, AudioTracks: lvlOneTrack})
	remuxArgs := buildArgs(Spec{Source: "in.mkv", SourceHeight: 1080, Method: MethodRemux, TranscodeAudio: true, AudioTracks: lvlOneTrack})
	pkgArgs := PackageArgs(PackageSpec{Source: "in.mkv", OutputDir: ".", SourceHeight: 1080, AudioTracks: lvlOneTrack})
	for name, args := range map[string][]string{"ladder": ladderArgs, "remux": remuxArgs, "package": pkgArgs} {
		i := slices.Index(args, "-b:a")
		if i < 0 || args[i+1] != "128k" {
			t.Errorf("%s: -b:a = %v, want 128k", name, args)
		}
	}
}
