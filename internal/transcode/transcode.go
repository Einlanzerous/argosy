// Package transcode is The Helm: it spawns, tracks, and tears down ffmpeg
// transcode sessions, exposing one source of truth for live playback sessions.
//
// A Manager owns a set of Sessions. Each Session drives one ffmpeg process via a
// Backend (LocalFFmpeg today; a remote-worker backend can satisfy the same
// contract later — see ARGY-57) that writes HLS artifacts into the session's
// output directory. Sessions are keyed deterministically by (account, item,
// start offset, encoder) so repeat requests for the same content join the
// existing session instead of spawning a duplicate ffmpeg. Idle sessions (no
// playlist/segment access for the idle TTL) are killed and their output purged,
// and the Manager kills everything on shutdown — no orphaned ffmpeg processes.
package transcode

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"sync"
	"time"
)

// ErrAtCapacity is returned by Start when the concurrent-session limit is
// reached; callers should surface back-pressure (HTTP 503) to the client.
var ErrAtCapacity = errors.New("transcode: at session capacity")

// State is the lifecycle state of a transcode session.
type State string

// Transcode methods: remux copies codecs into a browser-friendly container;
// transcode re-encodes. The decision engine (library) picks which.
const (
	MethodRemux     = "remux"
	MethodTranscode = "transcode"
)

// Session lifecycle states.
const (
	StateStarting State = "starting"
	StateRunning  State = "running"
	StateComplete State = "complete"
	StateFailed   State = "failed"
	StateStopped  State = "stopped"
)

// Progress is the live encode progress parsed from ffmpeg.
type Progress struct {
	// OutTimeMS is the encoded timeline position in milliseconds.
	OutTimeMS int64 `json:"outTimeMs"`
	// Speed is the encode speed as a multiple of realtime (e.g. 2.5 == 2.5x).
	Speed float64 `json:"speed"`
	// FPS is the current encode frame rate.
	FPS float64 `json:"fps"`
}

// AudioTrack describes one selectable source audio stream. When a source has 2+
// tracks the HLS builders emit every one as a per-language #EXT-X-MEDIA:TYPE=AUDIO
// rendition so clients can switch audio in-session — dub vs. sub (ARGY-126).
type AudioTrack struct {
	// Index is the 0-based position among the source's audio streams; it maps to
	// ffmpeg's `0:a:<Index>`.
	Index int
	// Language is the ISO code emitted as the rendition's LANGUAGE (e.g. "en",
	// "ja"); "und" when unknown. Clients label the track from this.
	Language string
	// Default marks the rendition players pick when the viewer has no preference.
	Default bool
}

// Spec describes a single transcode job handed to a Backend.
type Spec struct {
	SessionID    string
	Source       string // absolute path to the source media file
	OutputDir    string // directory the backend writes HLS artifacts into
	StartAt      float64
	Encoder      string // selected encoder backend (e.g. "software", "qsv")
	SourceHeight int    // source video height; drives the bitrate ladder (0 = unknown)
	Method       string // MethodRemux (copy codecs) or MethodTranscode (re-encode)
	// VideoCodec is the output video codec (CodecH264/CodecHEVC). For a transcode
	// it selects the encoder + ladder; for a remux it names the codec being
	// copied (so HEVC gets the hvc1 fMP4 tag). Empty defaults to H.264.
	VideoCodec string
	// TranscodeAudio, on the remux path, re-encodes audio to stereo AAC instead
	// of copying it (e.g. TrueHD/DTS alongside a copied 4K HEVC video stream).
	TranscodeAudio bool
	// AudioTracks are the source's selectable audio streams. With 2+ entries the
	// builders emit multi-rendition HLS (ARGY-126); 0–1 keeps the single-audio
	// output unchanged.
	AudioTracks []AudioTrack
	// NoAudio says the source is known to have no audio stream, so nothing may
	// map one (ARGY-345). Empty AudioTracks alone does not say that: it is also
	// what a source that was never probed looks like.
	NoAudio bool
	// BurnInSubtitle is the absolute source stream index of an image subtitle
	// (PGS/VOBSUB) to draw into the video (ARGY-59). Zero means none: stream 0
	// is the video, so it can never name a subtitle. A set value forces the
	// re-encode path — the overlay changes the pixels, so there is nothing left
	// to copy.
	BurnInSubtitle int
	// MinRungHeight/MaxRungHeight are the client's ladder hints (ARGY-179): the
	// transcode path encodes only the rungs boundedRungs keeps inside them, per
	// ruling 4 (maxHeight caps but the lowest rung is always kept; minHeight is
	// soft; never empty). 0 = no hint. Ignored on a remux. Not PackageSpec's
	// MaxHeight, which caps an offline package with different semantics.
	MinRungHeight int
	MaxRungHeight int
	// Quality is the viewer's level (ARGY-235); the zero value is auto. A level
	// is one capped H.264 re-encode and ignores the hints above.
	Quality Quality
}

// burnsIn reports whether this spec draws an image subtitle into the video.
func (s Spec) burnsIn() bool { return s.BurnInSubtitle > 0 }

// StartRequest is the caller-facing request to begin (or join) a session.
type StartRequest struct {
	ItemID    string
	AccountID string
	Source    string
	// SourceIdentity is the fileid identity of Source. An item keeps its id when
	// its file is replaced (ARGY-238), so the id alone can't tell a live encode
	// of the old file from a request for the new one.
	SourceIdentity string
	StartAt        float64 // seek offset in seconds
	Encoder        string
	SourceHeight   int
	Method         string       // MethodRemux or MethodTranscode (default transcode)
	VideoCodec     string       // output/copied video codec (CodecH264/CodecHEVC)
	TranscodeAudio bool         // remux: re-encode audio to AAC instead of copying
	AudioTracks    []AudioTrack // source audio streams; 2+ → multi-rendition HLS
	NoAudio        bool         // the source is known to have no audio stream
	BurnInSubtitle int          // source stream index of an image subtitle to burn in; 0 = none
	// MinRungHeight/MaxRungHeight shape the ladder (ARGY-179; 0 = no hint). The
	// session key takes the *effective* rung set they resolve to, not the raw
	// values, and drops them on a remux — see sessionID.
	MinRungHeight int
	MaxRungHeight int
	// Quality is the viewer's level (ARGY-235; zero = auto). A level always
	// re-encodes to one H.264 rung: Method, VideoCodec and the hints are
	// overridden for it (see levelRequest). The key carries it, so the levels of
	// one request never share a session.
	Quality Quality
}

// Session is an immutable snapshot of a transcode session's public state,
// suitable for the API and the The Helm dashboard.
type Session struct {
	ID        string `json:"id"`
	ItemID    string `json:"itemId"`
	AccountID string `json:"-"`
	Encoder   string `json:"encoder"`
	Method    string `json:"method"`
	// Rungs are the heights the session plans to encode, widest first — the
	// ladder after the client's hints (ARGY-179). Empty on a remux, which copies
	// one variant. A hardware→software fallback that swaps the codec re-resolves
	// it and logs the change, so a snapshot taken afterwards reads the new set.
	Rungs      []int     `json:"rungs,omitempty"`
	State      State     `json:"state"`
	StartAt    float64   `json:"startAt"`
	OutputDir  string    `json:"-"`
	Err        string    `json:"error,omitempty"`
	StartedAt  time.Time `json:"startedAt"`
	LastAccess time.Time `json:"lastAccess"`
	Progress   Progress  `json:"progress"`
	// ServedPlaylist/ServedSegment report how far the client got: a live session
	// with a playlist served and no segment is one that fetched the manifest and
	// walked away, which is what a rejected manifest looks like (ARGY-174). They
	// are internal to the Manager's consumers — the API DTO doesn't carry them.
	ServedPlaylist bool `json:"-"`
	ServedSegment  bool `json:"-"`
}

// Backend executes a transcode described by a Spec, writing HLS artifacts into
// spec.OutputDir and blocking until the encode finishes, errors, or ctx is
// cancelled. onProgress is called as encode progress is observed.
type Backend interface {
	Name() string
	Run(ctx context.Context, spec Spec, onProgress func(Progress)) error
}

// session is the Manager's internal, mutable view of a running transcode.
type session struct {
	id, itemID, accountID, encoder, method, outputDir string
	startAt                                           float64
	startedAt                                         time.Time

	mu         sync.Mutex
	state      State
	errMsg     string
	lastAccess time.Time
	progress   Progress
	rungs      []int // planned encode heights; rewritten by the software fallback
	// servedPlaylist/servedSegment record how far a client actually got. Both
	// are set only once an artifact has been handed over successfully — a 503
	// while the manifest is still being written means nothing was served.
	servedPlaylist bool
	servedSegment  bool
	// refetch tracks, per rendition, the media segment served last and how many
	// times in a row; refetchWarned holds the segments already reported, so a
	// loop is one log line and not one per request (ARGY-355).
	refetch       map[string]segmentRun
	refetchWarned map[string]bool

	cancel context.CancelFunc
	done   chan struct{}
}

func (s *session) snapshot() Session {
	s.mu.Lock()
	defer s.mu.Unlock()
	return Session{
		ID:         s.id,
		ItemID:     s.itemID,
		AccountID:  s.accountID,
		Encoder:    s.encoder,
		Method:     s.method,
		State:      s.state,
		StartAt:    s.startAt,
		OutputDir:  s.outputDir,
		Err:        s.errMsg,
		StartedAt:  s.startedAt,
		LastAccess: s.lastAccess,
		Progress:   s.progress,
		Rungs:      slices.Clone(s.rungs),

		ServedPlaylist: s.servedPlaylist,
		ServedSegment:  s.servedSegment,
	}
}

func (s *session) setState(st State, errMsg string) {
	s.mu.Lock()
	s.state = st
	if errMsg != "" {
		s.errMsg = errMsg
	}
	s.mu.Unlock()
}

// setEncoder updates the backend in use (e.g. after a hardware→software
// fallback) so snapshots report what's actually encoding.
func (s *session) setEncoder(enc string) {
	s.mu.Lock()
	s.encoder = enc
	s.mu.Unlock()
}

// setRungs replaces the planned rung set after a fallback changed the codec,
// so snapshots describe the ladder actually being encoded.
func (s *session) setRungs(rungs []int) {
	s.mu.Lock()
	s.rungs = rungs
	s.mu.Unlock()
}

func (s *session) touch(now time.Time) {
	s.mu.Lock()
	s.lastAccess = now
	s.mu.Unlock()
}

func (s *session) markServed(segment bool) {
	s.mu.Lock()
	if segment {
		s.servedSegment = true
	} else {
		s.servedPlaylist = true
	}
	s.mu.Unlock()
}

// segmentRun is one rendition's current run of identical segment serves.
type segmentRun struct {
	name  string
	count int
}

// SegmentRefetchLoopThreshold is how many serves in a row of one media segment
// are reported as a refetch loop. A healthy high-bitrate stream in Firefox was
// measured loading one segment 11 times while hls.js lowered its buffer target,
// and the web player's own guard gives up a segment within 20 failed appends,
// so 30 means a client that is not protected by that guard, or a guard that
// failed (ARGY-355).
const SegmentRefetchLoopThreshold = 30

// mediaSegment matches a media segment of either layout and captures its
// rendition: "" for the single output (stream_00003.m4s), the variant index
// for a master's (stream_1_00003.m4s). Init segments and playlists don't match.
var mediaSegment = regexp.MustCompile(`^stream_(?:(\d+)_)?\d+\.m4s$`)

// noteSegment records that name was served and returns the length of the run
// it extends, and whether that run has just reached the loop threshold for a
// segment not yet reported. A run is broken only by a different media segment
// of the same rendition: a multi-audio master interleaves its video and audio
// renditions' segments, and playlists and init segments are fetched between
// them, and none of that is the client moving on.
func (s *session) noteSegment(name string) (count int, loop bool) {
	m := mediaSegment.FindStringSubmatch(name)
	if m == nil {
		return 0, false
	}
	rendition := m[1]
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.refetch == nil {
		s.refetch = make(map[string]segmentRun)
		s.refetchWarned = make(map[string]bool)
	}
	run := s.refetch[rendition]
	if run.name != name {
		run = segmentRun{name: name}
	}
	run.count++
	s.refetch[rendition] = run
	if run.count == SegmentRefetchLoopThreshold && !s.refetchWarned[name] {
		s.refetchWarned[name] = true
		return run.count, true
	}
	return run.count, false
}

// neverStreamed reports that no segment was ever handed to a client, and
// whether a playlist was. The caller pairs it with producedSegments: encoded
// output nobody ever fetched is the shape of a client that took the manifest
// and refused it — every response is a 2xx, so nothing else in the log
// distinguishes it from a healthy session (ARGY-174).
func (s *session) neverStreamed() (never, gotPlaylist bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return !s.servedSegment, s.servedPlaylist
}

func (s *session) idleSince(cutoff time.Time) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.lastAccess.Before(cutoff)
}

func (s *session) updateProgress(p Progress) {
	s.mu.Lock()
	s.progress = p
	s.mu.Unlock()
}

// Manager owns the live set of transcode sessions.
type Manager struct {
	backend Backend
	workDir string
	idleTTL time.Duration
	maxSess int
	logger  *slog.Logger
	clock   func() time.Time

	mu       sync.Mutex
	sessions map[string]*session
}

// NewManager builds a Manager. workDir is where per-session HLS output lives;
// idleTTL is how long a session may go without a liveness signal (a
// playlist/segment request, or a playback progress heartbeat via TouchItem)
// before it's reaped; maxSess caps concurrent sessions.
func NewManager(backend Backend, workDir string, idleTTL time.Duration, maxSess int, logger *slog.Logger) *Manager {
	if idleTTL <= 0 {
		// A client buffered far ahead can go a while without fetching a
		// segment; keep the default generous so an actively-watched session
		// isn't reaped out from under a full buffer (ARGY-94). The progress
		// heartbeat (TouchItem) is the primary keep-alive; this is a backstop.
		idleTTL = 5 * time.Minute
	}
	if maxSess <= 0 {
		maxSess = 4
	}
	return &Manager{
		backend:  backend,
		workDir:  workDir,
		idleTTL:  idleTTL,
		maxSess:  maxSess,
		logger:   logger,
		clock:    time.Now,
		sessions: make(map[string]*session),
	}
}

// sessionID derives a deterministic id so repeat requests for the same content
// (same account, item, start offset bucket, and encoder) join one session.
func sessionID(req StartRequest) string {
	req = levelRequest(req)
	// Codec + method are part of the key so clients that negotiated different
	// outputs (e.g. an HEVC-capable client remuxing 4K vs one transcoding to
	// H.264 1080p) get distinct sessions rather than colliding on one. So is the
	// burned-in subtitle: the picture differs, so turning captions on must start
	// its own encode rather than join the one already running without them
	// (ARGY-59). And so is the source file's identity: a start that lands while
	// an encode of a since-replaced file is still live — up to 30 minutes when
	// paused — must not join it (ARGY-238). Identity rather than path, so a
	// replacement that keeps its filename is caught too.
	key := fmt.Sprintf("%s|%s|%s|%d|%s|%s|%s|%d", req.AccountID, req.ItemID, req.SourceIdentity,
		int64(req.StartAt), req.Encoder, resolveCodec(req.VideoCodec), req.Method, req.BurnInSubtitle)
	// The ladder hints key on the *effective* rung set, not the raw values, so
	// two clients whose different hints resolve to the same rungs share one
	// encode (ARGY-179). The heights are appended only when the hints changed
	// the set: an unhinted request's key is byte-identical to the pre-hint key,
	// so in-flight sessions rejoin across the deploy (ARGY-239), and a hint that
	// resolves to the full ladder joins the unhinted session. That join holds
	// for the codec the key was derived on: if a hardware→software fallback
	// later re-resolves the session on the H.264 ladder, it does so with the
	// hints of whichever request started it, so an unhinted HEVC start and a
	// minHeight=500 one share a key yet would fall back to {1080,720,480} and
	// {1080,720} respectively. The difference is only the 480 rung and minHeight
	// is soft, so the key deliberately does not carry the fallback codec.
	if shaped := shapedRungs(req); shaped != nil {
		key += "|" + FormatRungs(shaped)
	}
	// A level names its one rung, so it keys on the level and never on the hints
	// (shapedRungs is nil for it). Auto adds nothing.
	key += qualityKey(req.Quality)
	sum := sha256.Sum256([]byte(key))
	return hex.EncodeToString(sum[:])[:16]
}

// levelRequest makes a level's request say what a level is: a transcode to
// H.264, whatever the caller put in Method and VideoCodec. A request at auto is
// returned untouched.
func levelRequest(req StartRequest) StartRequest {
	if req.Quality.IsLevel() {
		req.Method = MethodTranscode
		req.VideoCodec = CodecH264
	}
	return req
}

// PlannedRungs is the rung set a request will encode, widest first: the one
// rung of a level (which never remuxes); nil for an auto remux — a copy has one
// variant by construction, so the hints are dropped before they reach the key
// or the encoder. A remux ladder is not planned. Otherwise it is the ladder for
// the source shaped by the hints per ruling 4 (see boundedRungs). The raw Method
// is read here, before Start normalises it: anything but MethodRemux is a
// transcode, as Start agrees.
func PlannedRungs(req StartRequest) []int {
	req = levelRequest(req)
	if req.Method == MethodRemux {
		return nil
	}
	return rungHeights(resolveRungs(req.SourceHeight, req.VideoCodec, req.MinRungHeight, req.MaxRungHeight, req.Quality))
}

// shapedRungs returns the planned heights only when the hints changed the set
// from the unbounded ladder; nil when there are no hints, on a remux, or when
// the hints resolve to the full ladder anyway.
func shapedRungs(req StartRequest) []int {
	if req.Quality.IsLevel() || req.Method == MethodRemux || (req.MinRungHeight <= 0 && req.MaxRungHeight <= 0) {
		return nil
	}
	planned := PlannedRungs(req)
	if slices.Equal(planned, rungHeights(rungsForCodec(req.SourceHeight, req.VideoCodec))) {
		return nil
	}
	return planned
}

// FormatRungs renders a rung set for a log line: "2160,1080,720", or "copy"
// for the empty set a remux carries.
func FormatRungs(rungs []int) string {
	if len(rungs) == 0 {
		return "copy"
	}
	parts := make([]string, len(rungs))
	for i, h := range rungs {
		parts[i] = strconv.Itoa(h)
	}
	return strings.Join(parts, ",")
}

// Start begins a new session for the request, or returns the existing one if a
// matching session is already live. Returns ErrAtCapacity at the concurrency
// limit.
func (m *Manager) Start(req StartRequest) (Session, error) {
	req = levelRequest(req)
	id := sessionID(req)

	m.mu.Lock()
	if s, ok := m.sessions[id]; ok {
		m.mu.Unlock()
		s.touch(m.clock())
		return s.snapshot(), nil
	}
	if len(m.sessions) >= m.maxSess {
		m.mu.Unlock()
		return Session{}, ErrAtCapacity
	}
	outputDir := filepath.Join(m.workDir, id)
	if err := os.MkdirAll(outputDir, 0o755); err != nil {
		m.mu.Unlock()
		return Session{}, fmt.Errorf("transcode: create output dir: %w", err)
	}
	method := req.Method
	if method != MethodRemux {
		method = MethodTranscode
	}
	now := m.clock()
	ctx, cancel := context.WithCancel(context.Background())
	s := &session{
		id: id, itemID: req.ItemID, accountID: req.AccountID, encoder: req.Encoder, method: method,
		outputDir: outputDir, startAt: req.StartAt, startedAt: now,
		state: StateStarting, lastAccess: now, cancel: cancel, done: make(chan struct{}),
		rungs: PlannedRungs(req),
	}
	m.sessions[id] = s
	m.mu.Unlock()

	go m.run(ctx, s, Spec{
		SessionID: id, Source: req.Source, OutputDir: outputDir,
		StartAt: req.StartAt, Encoder: req.Encoder, SourceHeight: req.SourceHeight, Method: method,
		VideoCodec: req.VideoCodec, TranscodeAudio: req.TranscodeAudio, AudioTracks: req.AudioTracks,
		NoAudio:        req.NoAudio,
		BurnInSubtitle: req.BurnInSubtitle,
		MinRungHeight:  req.MinRungHeight, MaxRungHeight: req.MaxRungHeight,
		Quality: req.Quality,
	})
	return s.snapshot(), nil
}

func (m *Manager) run(ctx context.Context, s *session, spec Spec) {
	defer close(s.done)
	s.setState(StateRunning, "")
	err := m.backend.Run(ctx, spec, s.updateProgress)

	// Hardware encode can fail at startup (driver missing, source codec the GPU
	// can't decode, bad device). If nothing was served yet, fall back to software
	// once so the session still plays. We don't retry once segments exist — a
	// client may already be mid-stream.
	if err != nil && ctx.Err() == nil && isHardwareEncoder(spec.Encoder) && !producedSegments(spec.OutputDir) {
		m.logger.Warn("transcode: hardware encode failed at startup, retrying on software",
			"id", s.id, "item", s.itemID, "encoder", spec.Encoder, "err", err)
		_ = cleanDir(spec.OutputDir)
		spec.Encoder = EncoderSoftware
		s.setEncoder(EncoderSoftware)
		if spec.Method == MethodTranscode {
			// Software HEVC (libx265) at 4K is impractically slow; drop to the
			// universal H.264 ladder so the session still plays at a sane speed.
			// The ladder changes with the codec (an HEVC {2160} becomes an H.264
			// {1080}), so the planned rung set is re-resolved under the same hints
			// and logged again: the decision line described the plan, this line
			// describes what is served. The session id is not recomputed — the
			// client already holds it.
			spec.VideoCodec = CodecH264
			rungs := rungHeights(resolveRungs(spec.SourceHeight, CodecH264, spec.MinRungHeight, spec.MaxRungHeight, spec.Quality))
			s.setRungs(rungs)
			m.logger.Info("transcode fallback", "id", s.id, "item", s.itemID,
				"encoder", EncoderSoftware, "codec", CodecH264, "rungs", FormatRungs(rungs))
		}
		err = m.backend.Run(ctx, spec, s.updateProgress)
	}

	switch {
	case ctx.Err() != nil:
		s.setState(StateStopped, "")
	case err != nil:
		s.setState(StateFailed, err.Error())
		m.logger.Error("transcode session failed", "id", s.id, "item", s.itemID, "err", err)
	default:
		s.setState(StateComplete, "")
	}
}

// producedSegments reports whether any media segment was written — i.e. the
// session got far enough that a client may have started playback.
func producedSegments(dir string) bool {
	matches, _ := filepath.Glob(filepath.Join(dir, "*.m4s"))
	return len(matches) > 0
}

// cleanDir empties a session's output dir before a fallback retry so stale
// partial artifacts don't mislead the muxer or clients.
func cleanDir(dir string) error {
	if err := os.RemoveAll(dir); err != nil {
		return err
	}
	return os.MkdirAll(dir, 0o755)
}

// Get returns a snapshot of the session, or ok=false if unknown.
func (m *Manager) Get(id string) (Session, bool) {
	m.mu.Lock()
	s, ok := m.sessions[id]
	m.mu.Unlock()
	if !ok {
		return Session{}, false
	}
	return s.snapshot(), true
}

// Touch marks a session as recently accessed (called on playlist/segment
// requests) so the idle reaper leaves it alone. Returns false if unknown.
func (m *Manager) Touch(id string) bool {
	m.mu.Lock()
	s, ok := m.sessions[id]
	m.mu.Unlock()
	if !ok {
		return false
	}
	s.touch(m.clock())
	return true
}

// MarkServed records that one of a session's artifacts was handed to a client;
// segment distinguishes a media segment (or init) from a playlist. Call it
// *after* the artifact has actually gone out — a 503 for a manifest that isn't
// written yet, or a 404, is not a client that got something. Unknown ids are
// ignored.
func (m *Manager) MarkServed(id string, segment bool) {
	m.mu.Lock()
	s, ok := m.sessions[id]
	m.mu.Unlock()
	if ok {
		s.markServed(segment)
	}
}

// NoteSegmentServed records that a session served the media segment name, and
// returns how many times in a row that segment has now been served and whether
// the run has just become a refetch loop (SegmentRefetchLoopThreshold). loop is
// true once per session and segment, so the caller can log it without
// repeating itself; the caller does the logging because it holds the request
// (device, file size). Names that are not media segments, and unknown sessions,
// return 0, false.
func (m *Manager) NoteSegmentServed(id, name string) (count int, loop bool) {
	m.mu.Lock()
	s, ok := m.sessions[id]
	m.mu.Unlock()
	if !ok {
		return 0, false
	}
	return s.noteSegment(name)
}

// TouchItem marks every live session for the given account+item as recently
// accessed and returns how many it touched. The playback progress heartbeat
// (PUT /progress) calls this: a client that has buffered far ahead stops
// fetching segments but keeps reporting progress, so without this the idle
// reaper would kill an actively-watched transcode and the next segment 404s
// once the buffer drains (ARGY-94).
func (m *Manager) TouchItem(accountID, itemID string) int {
	now := m.clock()
	m.mu.Lock()
	var live []*session
	for _, s := range m.sessions {
		if s.itemID == itemID && s.accountID == accountID {
			live = append(live, s)
		}
	}
	m.mu.Unlock()
	for _, s := range live {
		s.touch(now)
	}
	return len(live)
}

// Stop cancels a session's ffmpeg process, waits for it to exit (no zombies),
// and purges its output. Returns false if the session is unknown.
func (m *Manager) Stop(id string) bool {
	m.mu.Lock()
	s, ok := m.sessions[id]
	m.mu.Unlock()
	if !ok {
		return false
	}
	m.kill(s)
	return true
}

// LiveIDs returns the set of session IDs currently tracked — i.e. the output
// directories Ballast must not purge. Satisfies ballast.Live.
func (m *Manager) LiveIDs() map[string]bool {
	m.mu.Lock()
	out := make(map[string]bool, len(m.sessions))
	for id := range m.sessions {
		out[id] = true
	}
	m.mu.Unlock()
	return out
}

// List returns snapshots of all live sessions for the The Helm dashboard.
func (m *Manager) List() []Session {
	m.mu.Lock()
	out := make([]Session, 0, len(m.sessions))
	for _, s := range m.sessions {
		out = append(out, s.snapshot())
	}
	m.mu.Unlock()
	return out
}

// kill cancels, waits for the process to exit, then removes the session and its
// output directory.
func (m *Manager) kill(s *session) { m.teardown(s, true) }

// teardown cancels a session's ffmpeg process, waits for it to exit (no
// zombies), and purges its output. reportStalled is false during shutdown,
// where every live session is torn down mid-stream and "no segment served"
// says nothing about any client.
func (m *Manager) teardown(s *session, reportStalled bool) {
	s.cancel()
	<-s.done
	// Encoded output nobody ever fetched. Gated on segments actually existing:
	// without that this fires for every session abandoned before ffmpeg got
	// going, which says nothing about whether a client can play it.
	if never, gotPlaylist := s.neverStreamed(); reportStalled && never && producedSegments(s.outputDir) {
		m.logger.Warn("transcode: session encoded segments but never served one",
			"id", s.id, "item", s.itemID, "method", s.method, "playlistServed", gotPlaylist)
	}
	m.mu.Lock()
	delete(m.sessions, s.id)
	m.mu.Unlock()
	if err := os.RemoveAll(s.outputDir); err != nil {
		m.logger.Warn("transcode: purge output failed", "id", s.id, "err", err)
	}
}

// Run drives the idle reaper until ctx is cancelled, then shuts down every live
// session. Call it in a goroutine from main.
func (m *Manager) Run(ctx context.Context) {
	interval := m.idleTTL / 2
	if interval < time.Second {
		interval = time.Second
	}
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-ctx.Done():
			m.shutdown()
			return
		case <-ticker.C:
			m.reap()
		}
	}
}

func (m *Manager) reap() {
	cutoff := m.clock().Add(-m.idleTTL)
	m.mu.Lock()
	var stale []*session
	for _, s := range m.sessions {
		if s.idleSince(cutoff) {
			stale = append(stale, s)
		}
	}
	m.mu.Unlock()
	for _, s := range stale {
		m.logger.Info("transcode: reaping idle session", "id", s.id, "item", s.itemID)
		m.kill(s)
	}
}

func (m *Manager) shutdown() {
	m.mu.Lock()
	all := make([]*session, 0, len(m.sessions))
	for _, s := range m.sessions {
		all = append(all, s)
	}
	m.mu.Unlock()
	for _, s := range all {
		m.teardown(s, false)
	}
}
