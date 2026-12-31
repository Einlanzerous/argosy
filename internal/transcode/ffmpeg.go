package transcode

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"os/exec"
	"strconv"
	"strings"
	"syscall"
	"time"
)

// PlaylistName is the HLS master playlist ffmpeg writes and clients fetch first;
// it references the per-variant playlists (stream_N.m3u8).
const PlaylistName = "index.m3u8"

// LocalFFmpeg runs transcodes with the local ffmpeg binary. It is the default
// Backend; a remote-worker backend (ARGY-57) can implement the same interface.
type LocalFFmpeg struct {
	// Bin is the ffmpeg binary; defaults to "ffmpeg" when empty.
	Bin string
}

// Name identifies this backend.
func (LocalFFmpeg) Name() string { return "local-ffmpeg" }

func (b LocalFFmpeg) bin() string {
	if b.Bin != "" {
		return b.Bin
	}
	return "ffmpeg"
}

// Run builds the HLS ffmpeg invocation for spec, runs it from spec.OutputDir
// (so every artifact lands there), and streams progress. The process is killed
// (SIGTERM then forced after WaitDelay) when ctx is cancelled, so no ffmpeg is
// orphaned on stop/seek/shutdown.
func (b LocalFFmpeg) Run(ctx context.Context, spec Spec, onProgress func(Progress)) error {
	return b.exec(ctx, spec.OutputDir, buildArgs(spec), onProgress)
}

// exec runs ffmpeg with args from dir, streaming its -progress output to
// onProgress, and blocks until it exits. Shared by the HLS session path (Run)
// and the one-shot offline package path (Package): both want the same process
// discipline — cwd at the output dir so relative artifact names land there, and
// SIGTERM-then-force on ctx cancellation so nothing is orphaned.
func (b LocalFFmpeg) exec(ctx context.Context, dir string, args []string, onProgress func(Progress)) error {
	cmd := exec.CommandContext(ctx, b.bin(), args...)
	cmd.Dir = dir
	// Graceful stop: SIGTERM lets ffmpeg flush, then CommandContext force-kills
	// after WaitDelay if it ignores the signal.
	cmd.Cancel = func() error { return cmd.Process.Signal(syscall.SIGTERM) }
	cmd.WaitDelay = 5 * time.Second

	progress, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	if onProgress != nil {
		go parseProgress(progress, onProgress)
	} else {
		go func() { _, _ = io.Copy(io.Discard, progress) }()
	}
	return cmd.Wait()
}

// rung is one rendition of the adaptive bitrate ladder.
type rung struct {
	height       int
	videoBitrate string
	maxRate      string
	bufSize      string
}

// ladder is the H.264 bitrate ladder, widest first. It tops out at 1080p:
// H.264 at 2160p needs impractical bitrates, so true-4K output uses hevcLadder.
var ladder = []rung{
	{1080, "6M", "6400k", "12M"},
	{720, "3M", "3200k", "6M"},
	{480, "1500k", "1600k", "3M"},
}

// hevcLadder is the HEVC bitrate ladder. HEVC reaches similar quality at ~40%
// less bitrate than H.264, so it carries a viable 2160p rung for true 4K. Only
// used when the client negotiated HEVC and we must re-encode a >1080p source
// (the common 4K case is remux-copy, which never touches this).
var hevcLadder = []rung{
	{2160, "16M", "18M", "32M"},
	{1080, "4M", "4400k", "8M"},
	{720, "2M", "2200k", "4M"},
}

const audioBitrate = "128k"

// rungsForCodec returns the bitrate-ladder rungs for a source of the given
// height in the given output codec: every rung at or below the source height
// (never upscale). A source smaller than the smallest rung encodes at its own
// height; an unknown height collapses to a single conservative 720p rung.
func rungsForCodec(sourceHeight int, codec string) []rung {
	l := ladder
	if resolveCodec(codec) == CodecHEVC {
		l = hevcLadder
	}
	if sourceHeight <= 0 {
		// Unknown source: one conservative 720p rung (the 720 entry in either ladder).
		for _, r := range l {
			if r.height == 720 {
				return []rung{r}
			}
		}
		return []rung{l[len(l)-1]}
	}
	var out []rung
	for _, r := range l {
		if r.height <= sourceHeight {
			out = append(out, r)
		}
	}
	if len(out) == 0 {
		out = []rung{{sourceHeight, "1500k", "1600k", "3M"}}
	}
	return out
}

// boundedRungs shapes rungsForCodec's set with a client's minHeight/maxHeight
// hints (ARGY-179; 0 = no hint). The resolution is ruling 4 of that plan, in
// this order:
//
//  1. Drop rungs above maxHeight. If none survive, keep the lowest rung of the
//     set — the one case the client receives more than it asked for, because
//     nothing smaller exists for this source.
//  2. Drop rungs below minHeight. If that would empty the set, keep the single
//     highest surviving rung instead.
//
// So maxHeight is a hard cap (with the lowest-rung exception), minHeight is
// soft, and the result is never empty. On a 1080p H.264 source (1080/720/480):
// min=max=2160 → 1080; min=max=800 → 720; min=max=360 → 480; max=720 alone →
// 720, 480; min=1080 alone → 1080. Clients never need to know the ladder.
func boundedRungs(sourceHeight int, codec string, minHeight, maxHeight int) []rung {
	set := rungsForCodec(sourceHeight, codec)
	if maxHeight > 0 {
		var kept []rung
		for _, r := range set {
			if r.height <= maxHeight {
				kept = append(kept, r)
			}
		}
		if len(kept) == 0 {
			kept = []rung{set[len(set)-1]}
		}
		set = kept
	}
	if minHeight > 0 {
		var kept []rung
		for _, r := range set {
			if r.height >= minHeight {
				kept = append(kept, r)
			}
		}
		if len(kept) == 0 {
			kept = []rung{set[0]}
		}
		set = kept
	}
	return set
}

// rungHeights projects a rung set onto its heights, widest first.
func rungHeights(rungs []rung) []int {
	out := make([]int, 0, len(rungs))
	for _, r := range rungs {
		out = append(out, r.height)
	}
	return out
}

// buildArgs builds the ffmpeg arguments for an HLS encode, dispatching on the
// decision engine's choice: a remux copies the existing codecs into fMP4 (no
// re-encode), while a transcode re-encodes through the bitrate ladder. Paths
// are relative — ffmpeg runs with cwd == spec.OutputDir.
func buildArgs(spec Spec) []string {
	if spec.Quality.IsLevel() {
		// A level is a re-encode to one H.264 rung, whatever the spec says about
		// the method or the codec (ARGY-235). Say so once, here, so nothing below
		// (the codec declaration, the remux branch) can read a stale value.
		spec.Method, spec.VideoCodec = MethodTranscode, CodecH264
	}
	// A burned-in subtitle rewrites the pixels, so there is nothing to copy: the
	// decision engine already routes these to the transcode path, and this makes
	// a mistaken remux impossible rather than merely unlikely (ARGY-59).
	if spec.Method == MethodRemux && !spec.burnsIn() {
		return buildRemuxArgs(spec)
	}
	return buildTranscodeArgs(spec)
}

// videoSource is the filtergraph head that produces the video to encode: the
// source stream, with an image subtitle drawn over it when one is selected.
// ffmpeg decodes a bitmap subtitle stream into video frames when it is used as a
// filter input (its sub2video path), so the overlay is a plain two-input filter.
//
// The subtitle is composited at source resolution, before any rung scaling: PGS
// and VOBSUB bitmaps are authored against the source frame, so scaling the
// composited picture keeps the captions in proportion on every rung, while
// scaling first would leave them oversized.
func videoSource(spec Spec) string {
	if !spec.burnsIn() {
		return "[0:v]"
	}
	// The link label takes the absolute stream index, which is what the track id
	// carries — no mapping between ffprobe's numbering and a subtitle-relative
	// one, and so no way for the two to drift apart.
	return fmt.Sprintf("[0:v:0][0:%d]overlay", spec.BurnInSubtitle)
}

// buildRemuxArgs copies the source video into a single-variant CMAF HLS without
// re-encoding — the cheap path when the video codec is browser-playable but the
// container isn't (e.g. H.264/AAC in Matroska), or when a client can play the
// source codec natively (e.g. HEVC/4K). The video stream is always copied
// (preserving resolution, bit depth, and HDR — this is what makes true 4K
// possible). Audio is copied too, unless spec.TranscodeAudio is set, in which
// case only the audio is re-encoded to stereo AAC (e.g. TrueHD/DTS → AAC while
// the 4K HEVC video passes through untouched).
func buildRemuxArgs(spec Spec) []string {
	// Remux copies the video (no re-encode), so the encoder backend is
	// irrelevant; software contributes no hwaccel flags.
	args := inputArgs(spec, softwareEncoder{})
	args = append(args, "-map", "0:v:0")
	args = append(args, audioMaps(spec)...)
	args = append(args, "-c:v", "copy")
	if resolveCodec(spec.VideoCodec) == CodecHEVC {
		// Copied HEVC needs the hvc1 sample-entry tag for fMP4/MSE playback, and
		// hevcParamSetBSF to make the tag true (see below).
		args = append(args, "-tag:v", "hvc1", "-bsf:v", hevcParamSetBSF)
	}
	if spec.TranscodeAudio {
		args = append(args, "-c:a", "aac", "-b:a", audioBitrate, "-ac", "2")
	} else {
		args = append(args, "-c:a", "copy")
	}
	if multiAudio(spec) || needsCodecDeclaration(spec) {
		// One video variant sharing the audio group across every rendition. A
		// copied video stream has no encoder bitrate, so ffmpeg can't compute the
		// master playlist's BANDWIDTH and omits the video EXT-X-STREAM-INF
		// entirely — leaving a master with only audio renditions and nothing to
		// play. A -b:v hint populates BANDWIDTH so the variant is written; it does
		// NOT re-encode (copy ignores it), and BANDWIDTH is only a hint anyway for
		// a lone video variant.
		args = append(args, "-b:v", bandwidthHint(spec.SourceHeight))
		return append(args, hlsMasterTail(groupedVSM(1, spec))...)
	}
	return append(args, singleOutputTail()...)
}

// buildTranscodeArgs re-encodes the source. A single rung emits one media
// playlist (index.m3u8) directly; multiple rungs emit a master playlist + one
// variant playlist/init/segments per rung for adaptive streaming. The video
// codec/scale/hwaccel flags come from the selected encoder backend (software
// today; qsv/vaapi/nvenc in ARGY-30/61). The rung set is the ladder shaped by
// the client's minHeight/maxHeight hints (ARGY-179): only the surviving rungs
// are encoded, so a TV that asked for its display height alone gets one output.
func buildTranscodeArgs(spec Spec) []string {
	enc := encoderFor(spec.Encoder)
	codec := resolveCodec(spec.VideoCodec)
	rungs := resolveRungs(spec.SourceHeight, codec, spec.MinRungHeight, spec.MaxRungHeight, spec.Quality)
	if len(rungs) == 1 {
		return buildSingleTranscodeArgs(spec, enc, codec, rungs[0])
	}
	return buildLadderArgs(spec, enc, codec, rungs)
}

func buildSingleTranscodeArgs(spec Spec, enc videoEncoder, codec string, r rung) []string {
	args := inputArgs(spec, enc)
	if spec.burnsIn() {
		// Two inputs (video + subtitle) means a filter_complex rather than -vf,
		// and the encoded video is then the graph's output label instead of the
		// source stream.
		args = append(args, "-filter_complex",
			fmt.Sprintf("%s,%s[vout]", videoSource(spec), enc.scale(r.height)))
		args = append(args, "-map", "[vout]")
		args = append(args, audioMaps(spec)...)
	} else {
		args = append(args, "-map", "0:v:0")
		args = append(args, audioMaps(spec)...)
		args = append(args, "-vf", enc.scale(r.height))
	}
	args = append(args, enc.videoCodec(codec)...)
	args = append(args, enc.rateControl(-1, r)...)
	args = append(args, "-c:a", "aac", "-b:a", audioBitrateFor(spec.Quality), "-ac", "2")
	// An HEVC output needs its codec declared for the same reason a copy does
	// (see needsCodecDeclaration). A single-rung HEVC encode arises whenever the
	// client's minHeight/maxHeight hints shape the HEVC ladder down to one rung
	// (ARGY-179: a 4K TV asking for min=max=2160 on a 10-bit 4K source), so this
	// exit writes the same one-variant master with an audio rendition group that
	// buildRemuxArgs writes for a single-audio HEVC copy (ARGY-218) — the shape
	// that gives hls.js a CODECS string to gate on (ARGY-174). Without an
	// enumerated audio track there is no group to reference, and the encode
	// falls through to the bare media playlist like the copy does.
	if multiAudio(spec) || needsCodecDeclaration(spec) {
		return append(args, hlsMasterTail(groupedVSM(1, spec))...)
	}
	return append(args, singleOutputTail()...)
}

func buildLadderArgs(spec Spec, enc videoEncoder, codec string, rungs []rung) []string {
	n := len(rungs)
	args := inputArgs(spec, enc)

	// Split the video once and scale each branch to its rung height (-2 keeps
	// the width even and preserves aspect ratio). With a burned-in subtitle the
	// overlay happens once, before the split, so every rung shares one composite
	// instead of compositing per rung.
	var fc strings.Builder
	fmt.Fprintf(&fc, "%ssplit=%d", ladderHead(spec), n)
	for i := range rungs {
		fmt.Fprintf(&fc, "[v%d]", i)
	}
	for i, r := range rungs {
		fmt.Fprintf(&fc, ";[v%d]%s[v%do]", i, enc.scale(r.height), i)
	}
	args = append(args, "-filter_complex", fc.String())

	for i := range rungs {
		args = append(args, "-map", fmt.Sprintf("[v%do]", i))
	}
	switch {
	case spec.NoAudio:
		// Video-only variants (ARGY-345).
	case multiAudio(spec):
		// Each source track maps once and joins a shared audio group; the video
		// rungs reference it (below) rather than each carrying a muxed copy.
		args = append(args, audioMaps(spec)...)
	default:
		// Single-audio: the original scheme pairs one muxed audio copy per rung.
		for range rungs {
			args = append(args, "-map", "0:a:0")
		}
	}

	args = append(args, enc.videoCodec(codec)...)
	for i, r := range rungs {
		args = append(args, enc.rateControl(i, r)...)
	}
	args = append(args, "-c:a", "aac", "-b:a", audioBitrate, "-ac", "2")

	var vsm string
	if multiAudio(spec) || spec.NoAudio {
		vsm = groupedVSM(n, spec)
	} else {
		var b strings.Builder
		for i := range rungs {
			if i > 0 {
				b.WriteByte(' ')
			}
			fmt.Fprintf(&b, "v:%d,a:%d", i, i)
		}
		vsm = b.String()
	}
	return append(args, hlsMasterTail(vsm)...)
}

// ladderHead is the filtergraph prefix feeding the split: a bare source label
// needs no separator, while the overlay chain is joined to the split with a
// comma like any other filter.
func ladderHead(spec Spec) string {
	if spec.burnsIn() {
		return videoSource(spec) + ","
	}
	return videoSource(spec)
}

func inputArgs(spec Spec, enc videoEncoder) []string {
	args := []string{"-nostdin", "-hide_banner", "-loglevel", "error"}
	// Hardware backends inject device/hwaccel init here, before the input.
	args = append(args, enc.globalArgs()...)
	if spec.StartAt > 0 {
		args = append(args, "-ss", strconv.FormatFloat(spec.StartAt, 'f', 3, 64))
		// Remux copies the video, so a seek lands on the keyframe at/before
		// StartAt either way — accurate seek can't trim a copied GOP. But with
		// accurate seek ffmpeg still drops the audio packets between that
		// keyframe and the exact StartAt while keeping the video from the
		// keyframe, so the re-encoded audio starts ~1 GOP late and trails the
		// video (ARGY-84). -noaccurate_seek keeps both streams entering at the
		// same keyframe, restoring A/V sync. The transcode path re-encodes the
		// video and can seek to the exact frame, so it keeps accurate seek.
		if spec.Method == MethodRemux {
			args = append(args, "-noaccurate_seek")
		}
	}
	return append(args, "-i", spec.Source)
}

// singleOutputTail writes one media playlist directly at index.m3u8 (no master,
// no %v variant substitution — which ffmpeg does not expand in the init
// filename for a lone variant).
func singleOutputTail() []string {
	return []string{
		"-f", "hls", "-hls_time", "4", "-hls_playlist_type", "event",
		"-hls_segment_type", "fmp4", "-hls_flags", "independent_segments",
		"-hls_fmp4_init_filename", "init.mp4",
		"-hls_segment_filename", "stream_%05d.m4s",
		"-progress", "pipe:1",
		PlaylistName,
	}
}

// hlsMasterTail writes a master playlist (index.m3u8) plus %v-templated variant
// playlists/inits/segments, driven by the var_stream_map vsm. Shared by the
// bitrate ladder and the multi-audio (EXT-X-MEDIA) paths.
func hlsMasterTail(vsm string) []string {
	return []string{
		"-f", "hls", "-hls_time", "4", "-hls_playlist_type", "event",
		"-hls_segment_type", "fmp4", "-hls_flags", "independent_segments",
		"-hls_fmp4_init_filename", "init_%v.mp4",
		"-master_pl_name", PlaylistName,
		"-var_stream_map", vsm,
		"-hls_segment_filename", "stream_%v_%05d.m4s",
		"-progress", "pipe:1",
		"stream_%v.m3u8",
	}
}

// audioGroup is the HLS AUDIO group-id shared by every video variant and audio
// rendition on the multi-audio path.
const audioGroup = "aud"

// bandwidthHint is an approximate video bitrate (an ffmpeg -b:v value) by source
// height. It exists only to populate the master playlist's BANDWIDTH on the
// copied (remux) multi-audio path so ffmpeg writes the video EXT-X-STREAM-INF;
// it never drives a re-encode, and the exact value is immaterial for a lone
// video variant.
func bandwidthHint(height int) string {
	switch {
	case height >= 2160:
		return "20M"
	case height >= 1080:
		return "8M"
	case height >= 720:
		return "4M"
	case height > 0:
		return "2M"
	default:
		return "6M"
	}
}

// multiAudio reports whether the spec carries 2+ selectable audio tracks — the
// EXT-X-MEDIA audio-group path (ARGY-126). With 0–1 tracks the builders keep the
// original single-audio output byte-for-byte.
func multiAudio(spec Spec) bool { return len(spec.AudioTracks) >= 2 }

// hevcParamSetBSF is applied to every copied HEVC stream so the fMP4 gets a
// complete hvcC (the decoder configuration record) in its init segment.
//
// The `hvc1` sample-entry tag promises the parameter sets — VPS/SPS/PPS — live
// in that record rather than in the bitstream. ffmpeg keeps that promise by
// copying the source's decoder config through, which works only when the source
// container carries one. Some sources don't: a Matroska CodecPrivate is allowed
// to be a bare 23-byte HEVCDecoderConfigurationRecord with numOfArrays = 0,
// leaving the parameter sets in-band ahead of each keyframe. Handed one of
// those, ffmpeg cannot honour hvc1's completeness requirement — and instead of
// failing, it writes an *empty* hvcC: an 8-byte box, header and no payload, with
// no warning at any log level.
//
// The result is undecodable by anything. There is no lengthSizeMinusOne, so the
// samples cannot even be split into NAL units — `ffmpeg -i` on the concatenated
// init + segment reports "Error splitting the input into NAL units" against our
// own output. In the browser it surfaces one step later than that sounds: MSE
// parses containers, not bitstreams, so the SourceBuffer is created and segment
// 0 appends and buffers, and only then does the media element report "could not
// be decoded" (ARGY-222).
//
// hls.js makes the same failure look like a codec-string bug, which is the trap
// here. With nothing in the hvcC to parse it logs
//
//	[passthrough-remuxer]: Unhandled video codec "hvc1" in mp4 MAP
//
// falls back to the bare 4CC, and then substitutes a hardcoded placeholder —
// `hvc1.1.6.L120.90`, Main profile at level 4.0 — for the accurate CODECS string
// we declared (ARGY-218 put that string in the manifest, and it is discarded
// here). So the console shows a SourceBuffer opened at the wrong profile and
// level, and the tempting fix is to argue hls.js out of the substitution. It
// would not have helped: the placeholder is a symptom of the empty hvcC, and the
// bitstream stays undecodable however it is labelled.
//
// hevc_mp4toannexb converts the copied samples to Annex B, which puts the
// in-band parameter sets where the muxer looks for them; it then rebuilds the
// hvcC from the bitstream on the way back into fMP4. Applied unconditionally to
// the copy path rather than gated on the source shape, because it changes
// nothing where it isn't needed: a source that already carries complete
// parameter sets comes out with the same codec string either way (verified on
// both Matroska shapes and on an already-Annex-B mpegts source). It is a
// bitstream filter — no re-encode, so true 4K passes through untouched.
const hevcParamSetBSF = "hevc_mp4toannexb"

// needsCodecDeclaration reports whether this spec must emit a *master* playlist
// purely so the output declares CODECS, even though one audio track would
// otherwise take the cheaper single-variant path.
//
// A copied HEVC stream is the case. singleOutputTail writes a media playlist,
// which carries no CODECS at all, and one init.mp4 muxing hvc1 video with mp4a
// audio. hls.js then has nothing declared to work from and cannot recover the
// codec from the init segment either — it logs
//
//	[passthrough-remuxer]: Unhandled video codec "hvc1" in mp4 MAP
//
// falls back to the bare 4CC, and calls addSourceBuffer with
// `video/mp4;codecs=mp4a.40.2,hvc1`. That is not a valid HEVC codec string —
// profile, level and constraint bytes are all missing — so browsers reject it
// ("MediaSource.addSourceBuffer: Can't play type"), the error is fatal, and
// playback dies on segment 0 (ARGY-218).
//
// The master path writes CODECS="hvc1.<profile>.4.L<level>.B01", which
// NormalizePlaylist repairs to ".B0" on the way out (ARGY-174), giving hls.js a
// declared string to fall back on. This is the shape multi-audio HEVC has always
// used, and the only HEVC shape observed playing.
//
// The "cannot recover the codec from the init segment" half of that has since
// been fixed at its source: the init segment carried an *empty* hvcC, which is
// why there was nothing to parse. See hevcParamSetBSF (ARGY-222) — a complete
// hvcC is what actually makes the stream decodable, and hls.js prefers its own
// parse of it over the declared CODECS anyway. This function now guards only the
// missing-attribute half.
//
// Restricted to HEVC deliberately. H.264 remuxes are unaffected — ffmpeg writes
// a complete avcC and hls.js parses avc1 out of it correctly — and they are the
// common single-audio case, so leaving them on the byte-for-byte original output
// keeps this fix off a path that already works.
//
// Requires that the audio is known: either an enumerated track, for
// audioGroupVSM to build the group from, or a source known to have none, whose
// one variant references no group (ARGY-345). A source with no stored ffprobe
// JSON is neither, and falls through to the single-variant output as before.
func needsCodecDeclaration(spec Spec) bool {
	return resolveCodec(spec.VideoCodec) == CodecHEVC && (spec.NoAudio || len(spec.AudioTracks) > 0)
}

// audioMaps returns the -map flags for the audio streams: every selectable
// source track on the multi-audio path (one output stream each, in track order),
// else just the first (0:a:0), and nothing for a source known to have no audio:
// ffmpeg exits on a map that matches no stream (ARGY-345).
func audioMaps(spec Spec) []string {
	if spec.NoAudio {
		return nil
	}
	if !multiAudio(spec) {
		if spec.Quality.IsLevel() {
			// A level sends titles that used to be copied down the encode path,
			// and some of them have no audio stream at all. An optional map lets
			// ffmpeg write the video alone instead of exiting non-zero (ARGY-235).
			// Auto keeps the unconditional map: its arguments must not change.
			return []string{"-map", "0:a:0?"}
		}
		return []string{"-map", "0:a:0"}
	}
	out := make([]string, 0, len(spec.AudioTracks)*2)
	for _, t := range spec.AudioTracks {
		out = append(out, "-map", fmt.Sprintf("0:a:%d", t.Index))
	}
	return out
}

// groupedVSM is the var_stream_map for nVideo variants that carry no muxed
// audio: bound to the shared audio group, or alone when the source is silent.
func groupedVSM(nVideo int, spec Spec) string {
	if !spec.NoAudio {
		return audioGroupVSM(nVideo, spec.AudioTracks)
	}
	variants := make([]string, nVideo)
	for i := range variants {
		variants[i] = fmt.Sprintf("v:%d", i)
	}
	return strings.Join(variants, " ")
}

// audioGroupVSM builds a var_stream_map binding nVideo video renditions to a
// shared audio group of tracks (EXT-X-MEDIA): each video variant references the
// group; each track becomes its own audio rendition carrying LANGUAGE and, for
// exactly one, DEFAULT. Output audio index a:i follows audioMaps' order.
//
// Deliberately no `name:` field: in ffmpeg's var_stream_map `name:` sets the
// output *playlist filename* (→ stream_<name>.m3u8), not the EXT-X-MEDIA NAME
// attribute — a non-numeric name would break the transcodeFile allowlist regex
// and the numeric segment layout. The EXT-X-MEDIA NAME is ffmpeg-generated
// ("audio_N"); clients label tracks from LANGUAGE instead.
func audioGroupVSM(nVideo int, tracks []AudioTrack) string {
	var b strings.Builder
	for i := 0; i < nVideo; i++ {
		if i > 0 {
			b.WriteByte(' ')
		}
		fmt.Fprintf(&b, "v:%d,agroup:%s", i, audioGroup)
	}
	// Exactly one rendition must be DEFAULT so players auto-pick audio; honor the
	// source's default disposition, else fall back to the first track.
	def := 0
	for i, t := range tracks {
		if t.Default {
			def = i
			break
		}
	}
	for i, t := range tracks {
		b.WriteByte(' ')
		lang := t.Language
		if lang == "" {
			lang = "und"
		}
		fmt.Fprintf(&b, "a:%d,agroup:%s,language:%s", i, audioGroup, lang)
		if i == def {
			b.WriteString(",default:yes")
		}
	}
	return b.String()
}

// parseProgress reads ffmpeg's -progress key=value stream and reports a Progress
// snapshot at each "progress=" boundary (ffmpeg emits one per stats interval).
func parseProgress(r io.Reader, onProgress func(Progress)) {
	sc := bufio.NewScanner(r)
	var cur Progress
	for sc.Scan() {
		key, val, ok := strings.Cut(sc.Text(), "=")
		if !ok {
			continue
		}
		switch strings.TrimSpace(key) {
		case "out_time_us":
			if v, err := strconv.ParseInt(strings.TrimSpace(val), 10, 64); err == nil {
				cur.OutTimeMS = v / 1000
			}
		case "fps":
			if v, err := strconv.ParseFloat(strings.TrimSpace(val), 64); err == nil {
				cur.FPS = v
			}
		case "speed":
			// e.g. "2.53x"
			if v, err := strconv.ParseFloat(strings.TrimSpace(strings.TrimSuffix(strings.TrimSpace(val), "x")), 64); err == nil {
				cur.Speed = v
			}
		case "progress":
			onProgress(cur)
		}
	}
}
