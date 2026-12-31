package transcode

import (
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"
)

// A source with no audio stream used to fail on every path but direct play:
// "-map 0:a:0" matches nothing and ffmpeg exits before writing a playlist
// (ARGY-345). These run the real builders through the real ffmpeg.

func genSilentSource(t *testing.T, ffmpeg, path, encoder string) {
	t.Helper()
	args := []string{
		"-y", "-nostdin", "-hide_banner", "-loglevel", "error",
		"-f", "lavfi", "-i", "testsrc=duration=4:size=1280x720:rate=24",
		"-pix_fmt", "yuv420p", "-c:v", encoder, "-preset", "ultrafast",
	}
	if encoder == "libx265" {
		args = append(args, "-x265-params", "log-level=none")
	}
	run(t, ffmpeg, filepath.Dir(path), append(args, "-an", path))
}

func TestSilentSourceStreams(t *testing.T) {
	ffmpeg, ffprobe := requireMedia(t)
	dir := t.TempDir()
	h264, hevc := filepath.Join(dir, "h264.mkv"), filepath.Join(dir, "hevc.mkv")
	genSilentSource(t, ffmpeg, h264, "libx264")
	genSilentSource(t, ffmpeg, hevc, "libx265")

	for _, tc := range []struct {
		name     string
		spec     Spec
		variants int    // 0 = a bare media playlist
		codecs   string // prefix each variant's CODECS must have
	}{
		{"h264 copy", Spec{Source: h264, Method: MethodRemux}, 0, ""},
		{"hevc copy", Spec{Source: hevc, Method: MethodRemux, VideoCodec: CodecHEVC}, 1, "hvc1."},
		{"ladder", Spec{Source: h264, Method: MethodTranscode}, 2, "avc1."},
		{"single rung", Spec{Source: h264, Method: MethodTranscode, MinRungHeight: 480, MaxRungHeight: 480}, 0, ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			spec := tc.spec
			spec.OutputDir, spec.Encoder, spec.SourceHeight, spec.NoAudio = t.TempDir(), EncoderSoftware, 720, true
			run(t, ffmpeg, spec.OutputDir, buildArgs(spec))

			playlist := filepath.Join(spec.OutputDir, PlaylistName)
			body := string(NormalizePlaylist([]byte(mustRead(t, playlist))))
			if got := strings.Count(body, "#EXT-X-STREAM-INF"); got != tc.variants {
				t.Fatalf("%d variants, want %d:\n%s", got, tc.variants, body)
			}
			if strings.Contains(body, "TYPE=AUDIO") || strings.Contains(body, "mp4a") {
				t.Errorf("playlist declares audio the source does not have:\n%s", body)
			}
			if tc.variants > 0 {
				// The whole attribute is one video codec, with no empty entry
				// left where the audio codec would have been.
				if c := codecsAttr(t, body); !strings.HasPrefix(c, tc.codecs) || strings.Contains(c, ",") {
					t.Errorf("CODECS = %q, want one %s codec", c, tc.codecs)
				}
			}
			types, _, _ := streamInfo(t, ffprobe, playlist)
			if !slices.Equal(types, []string{"video"}) {
				t.Errorf("streams = %v, want video only", types)
			}
			// Decode every frame: a playlist can parse and still not play.
			run(t, ffmpeg, spec.OutputDir, []string{
				"-nostdin", "-v", "error", "-xerror", "-i", playlist, "-map", "0:v", "-f", "null", "-",
			})
		})
	}
}

func TestSilentSourcePackage(t *testing.T) {
	ffmpeg, ffprobe := requireMedia(t)
	src := filepath.Join(t.TempDir(), "silent.mkv")
	genSilentSource(t, ffmpeg, src, "libx264")
	out := t.TempDir()
	run(t, ffmpeg, out, PackageArgs(PackageSpec{
		Source: src, OutputDir: out, Encoder: EncoderSoftware, SourceHeight: 720,
	}))
	types, _, _ := streamInfo(t, ffprobe, filepath.Join(out, PackageName))
	if !slices.Equal(types, []string{"video"}) {
		t.Errorf("streams = %v, want video only", types)
	}
}

// An unprobed source also has no AudioTracks, but it may well have sound, so it
// must keep asking for it.
func TestUnprobedSourceStillMapsAudio(t *testing.T) {
	for _, m := range []string{MethodRemux, MethodTranscode} {
		args := buildArgs(Spec{Source: "in.mkv", Method: m})
		if !slices.Contains(args, "0:a:0") {
			t.Errorf("%s: no audio map in %v", m, args)
		}
	}
}

func TestStartCarriesNoAudio(t *testing.T) {
	be := &levelBackend{}
	m := NewManager(be, t.TempDir(), time.Minute, 4, discardLogger())
	t.Cleanup(m.shutdown)
	req := newReq("silent")
	req.NoAudio = true
	if _, err := m.Start(req); err != nil {
		t.Fatal(err)
	}
	if !be.waitSpecs(t, 1)[0].NoAudio {
		t.Error("the backend was not told the source has no audio")
	}
}
