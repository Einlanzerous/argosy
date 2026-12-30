package transcode

import (
	"context"
	"os"
	"os/exec"
	"path/filepath"
	"slices"
	"sort"
	"strconv"
	"strings"
	"testing"
)

// These tests run the real argument builders through the real ffmpeg and look
// at what comes out (ARGY-235). They skip only under -short. A missing ffmpeg
// or ffprobe is a failure, not a skip: the ci.yml go job installs the pinned
// package (ffprobe ships in it) and fails before the tests if it is absent, so
// a green job means these ran.

func requireMedia(t *testing.T) (ffmpeg, ffprobe string) {
	t.Helper()
	if testing.Short() {
		t.Skip("integration test needs ffmpeg")
	}
	var err error
	if ffmpeg, err = exec.LookPath("ffmpeg"); err != nil {
		t.Fatalf("ffmpeg is required: %v", err)
	}
	if ffprobe, err = exec.LookPath("ffprobe"); err != nil {
		t.Fatalf("ffprobe is required: %v", err)
	}
	return ffmpeg, ffprobe
}

// genNoiseSource writes a 12 s 1080p noise video with a sine track. Noise is the
// worst case for a rate cap: nothing to predict, so the encoder uses every bit
// the cap allows. It is stored at a modest bitrate so the file stays small.
func genNoiseSource(t *testing.T, ffmpeg, dir string) string {
	t.Helper()
	path := filepath.Join(dir, "noise.mkv")
	run(t, ffmpeg, dir, []string{
		"-y", "-nostdin", "-hide_banner", "-loglevel", "error",
		"-f", "lavfi", "-i", "color=c=gray:s=1920x1080:r=24:d=12,noise=alls=100:allf=t+u",
		"-f", "lavfi", "-i", "sine=frequency=440:duration=12",
		"-map", "0:v", "-map", "1:a",
		"-c:v", "libx264", "-preset", "ultrafast", "-b:v", "12M", "-c:a", "aac", path,
	})
	return path
}

type pkt struct {
	t    float64
	size int
}

// packets lists a stream's packets by presentation time.
func packets(t *testing.T, ffprobe, playlist, stream string) []pkt {
	t.Helper()
	out, err := exec.CommandContext(context.Background(), ffprobe, "-v", "error", "-select_streams", stream,
		"-show_entries", "packet=pts_time,size", "-of", "csv=p=0", playlist).Output()
	if err != nil {
		t.Fatalf("ffprobe packets %s: %v", stream, err)
	}
	var ps []pkt
	for _, line := range strings.Split(strings.TrimSpace(string(out)), "\n") {
		a, b, ok := strings.Cut(strings.TrimSpace(line), ",")
		if !ok {
			continue
		}
		ts, err1 := strconv.ParseFloat(a, 64)
		sz, err2 := strconv.Atoi(strings.TrimSuffix(b, ","))
		if err1 != nil || err2 != nil {
			continue
		}
		ps = append(ps, pkt{ts, sz})
	}
	sort.Slice(ps, func(i, j int) bool { return ps[i].t < ps[j].t })
	return ps
}

// rates returns a stream's average bitrate in kbps over its packets' span and
// the highest bitrate of any 4 s window that lies wholly inside it.
func rates(ps []pkt, duration float64) (avgKbps, worst4sKbps float64) {
	total := 0
	for _, p := range ps {
		total += p.size
	}
	avgKbps = float64(total) * 8 / duration / 1000
	for _, start := range ps {
		if start.t+4 > duration {
			break
		}
		sum := 0
		for _, p := range ps {
			if p.t >= start.t && p.t < start.t+4 {
				sum += p.size
			}
		}
		worst4sKbps = max(worst4sKbps, float64(sum)*8/4/1000)
	}
	return avgKbps, worst4sKbps
}

// streamInfo reports the distinct codec types and codec names of a playlist's
// streams, and the video height. ffprobe prints each stream as
// "codec_name,codec_type[,height]" and lists an HLS playlist's streams twice.
func streamInfo(t *testing.T, ffprobe, playlist string) (types []string, codecs []string, height int) {
	t.Helper()
	out, err := exec.CommandContext(context.Background(), ffprobe, "-v", "error",
		"-show_entries", "stream=codec_name,codec_type,height", "-of", "csv=p=0", playlist).Output()
	if err != nil {
		t.Fatalf("ffprobe streams: %v", err)
	}
	for _, line := range strings.Split(strings.TrimSpace(string(out)), "\n") {
		f := strings.Split(strings.TrimSpace(line), ",")
		if len(f) < 2 {
			continue
		}
		if !slices.Contains(codecs, f[0]) {
			codecs = append(codecs, f[0])
		}
		if !slices.Contains(types, f[1]) {
			types = append(types, f[1])
		}
		if f[1] == "video" && len(f) > 2 {
			height, _ = strconv.Atoi(f[2])
		}
	}
	return types, codecs, height
}

func mustRead(t *testing.T, path string) string {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return string(b)
}

func segments(t *testing.T, dir string) int {
	t.Helper()
	m, _ := filepath.Glob(filepath.Join(dir, "*.m4s"))
	return len(m)
}

// TestQualityLevelsProducedOutput: criterion (a). Low and Medium on a 1080p
// noise source come out at the stated height and inside the stated bitrates,
// as one bare media playlist.
func TestQualityLevelsProducedOutput(t *testing.T) {
	ffmpeg, ffprobe := requireMedia(t)
	src := genNoiseSource(t, ffmpeg, t.TempDir())

	for _, tc := range []struct {
		q                  Quality
		height             int
		avgMin, avgMax     float64 // video, kbps
		windowMax          float64 // video, 4 s, kbps
		audioMin, audioMax float64
	}{
		{QualityLow, 360, 500, 800, 1200, 40, 80},
		{QualityMedium, 720, 2400, 3400, 4800, 90, 160},
	} {
		t.Run(string(tc.q), func(t *testing.T) {
			out := t.TempDir()
			run(t, ffmpeg, out, buildArgs(Spec{
				Source: src, OutputDir: out, Method: MethodTranscode, Encoder: EncoderSoftware,
				SourceHeight: 1080, Quality: tc.q, AudioTracks: []AudioTrack{{Index: 0, Language: "en", Default: true}},
			}))
			playlist := filepath.Join(out, PlaylistName)
			if strings.Contains(mustRead(t, playlist), "EXT-X-STREAM-INF") {
				t.Error("a level should be a bare media playlist, but it has an EXT-X-STREAM-INF")
			}
			types, codecs, height := streamInfo(t, ffprobe, playlist)
			if height != tc.height {
				t.Errorf("height = %d, want %d", height, tc.height)
			}
			if !slices.Contains(types, "video") || !slices.Contains(types, "audio") || !slices.Contains(codecs, "h264") {
				t.Errorf("streams = %v %v, want h264 video and audio", types, codecs)
			}
			avg, worst := rates(packets(t, ffprobe, playlist, "v:0"), 12)
			t.Logf("%s video: average %.0f kbps, worst 4 s window %.0f kbps", tc.q, avg, worst)
			if avg < tc.avgMin || avg > tc.avgMax {
				t.Errorf("video average %.0f kbps outside %.0f-%.0f", avg, tc.avgMin, tc.avgMax)
			}
			if worst > tc.windowMax {
				t.Errorf("worst 4 s video window %.0f kbps above %.0f", worst, tc.windowMax)
			}
			aavg, _ := rates(packets(t, ffprobe, playlist, "a:0"), 12)
			t.Logf("%s audio: average %.0f kbps", tc.q, aavg)
			if aavg < tc.audioMin || aavg > tc.audioMax {
				t.Errorf("audio average %.0f kbps outside %.0f-%.0f", aavg, tc.audioMin, tc.audioMax)
			}
		})
	}
}

// TestQualityLevelsSourceWithoutAudio: criterion (b). A source with no audio
// stream at all used to fail the encode path ("-map 0:a:0" matches nothing);
// a level sends titles down that path that direct-played before, so it maps
// audio optionally and writes the video alone.
func TestQualityLevelsSourceWithoutAudio(t *testing.T) {
	ffmpeg, ffprobe := requireMedia(t)
	dir := t.TempDir()
	src := filepath.Join(dir, "silent.mp4")
	run(t, ffmpeg, dir, []string{
		"-y", "-nostdin", "-hide_banner", "-loglevel", "error",
		"-f", "lavfi", "-i", "testsrc=duration=4:size=640x480:rate=24",
		"-c:v", "libx264", "-preset", "ultrafast", "-an", src,
	})
	for _, q := range []Quality{QualityLow, QualityMedium} {
		t.Run(string(q), func(t *testing.T) {
			out := t.TempDir()
			run(t, ffmpeg, out, buildArgs(Spec{
				Source: src, OutputDir: out, Method: MethodTranscode, Encoder: EncoderSoftware,
				SourceHeight: 480, Quality: q,
			}))
			if segments(t, out) == 0 {
				t.Fatal("no segments written")
			}
			types, _, _ := streamInfo(t, ffprobe, filepath.Join(out, PlaylistName))
			if !slices.Contains(types, "video") || slices.Contains(types, "audio") {
				t.Errorf("streams = %v, want video and no audio", types)
			}
		})
	}
}

// TestQualityLevelTwoAudioMaster: criterion (c). With two audio tracks a level
// is a master playlist with exactly one video variant and both renditions.
func TestQualityLevelTwoAudioMaster(t *testing.T) {
	ffmpeg, _ := requireMedia(t)
	dir := t.TempDir()
	src := filepath.Join(dir, "two.mkv")
	genMultiAudioSource(t, ffmpeg, src)

	out := t.TempDir()
	run(t, ffmpeg, out, buildArgs(Spec{
		Source: src, OutputDir: out, Method: MethodTranscode, Encoder: EncoderSoftware, SourceHeight: 240,
		Quality:     QualityLow,
		AudioTracks: []AudioTrack{{Index: 0, Language: "en", Default: true}, {Index: 1, Language: "ja"}},
	}))
	master := mustRead(t, filepath.Join(out, PlaylistName))
	if n := strings.Count(master, "#EXT-X-STREAM-INF"); n != 1 {
		t.Errorf("EXT-X-STREAM-INF count = %d, want 1:\n%s", n, master)
	}
	if n := strings.Count(master, "#EXT-X-MEDIA:TYPE=AUDIO"); n != 2 {
		t.Errorf("audio renditions = %d, want 2:\n%s", n, master)
	}
	if segments(t, out) == 0 {
		t.Error("no segments written")
	}
}

// TestQualityLevelBurnIn: criterion (d). The existing 320x240 PGS fixture at
// Low: the overlay is drawn (by the existing brightFrames count) and the output
// is the source's own 240 high, since Low never upscales.
func TestQualityLevelBurnIn(t *testing.T) {
	ffmpeg, ffprobe := requireMedia(t)
	src := filepath.Join(t.TempDir(), "src.mkv")
	genPGSSource(t, ffmpeg, src)

	out := t.TempDir()
	run(t, ffmpeg, out, buildArgs(Spec{
		Source: src, OutputDir: out, Method: MethodTranscode, Encoder: EncoderSoftware,
		SourceHeight: 240, BurnInSubtitle: 2, Quality: QualityLow,
	}))
	playlist := filepath.Join(out, PlaylistName)
	if bright := brightFrames(t, ffmpeg, out, playlist); bright == 0 {
		t.Error("no frame carries the subtitle: the overlay drew nothing at Low")
	}
	if _, _, h := streamInfo(t, ffprobe, playlist); h != 240 {
		t.Errorf("height = %d, want 240", h)
	}
}
