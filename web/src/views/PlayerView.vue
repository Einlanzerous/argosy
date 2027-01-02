<script setup lang="ts">
import { computed, onBeforeUnmount, onMounted, ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import Hls from 'hls.js'
import { api, describeLoadError, getToken } from '@/api/client'
import { CLIENT_HEADER, CLIENT_ID } from '@/lib/clientId'
import { posterStyle } from '@/lib/poster'
import { PauseIntent } from '@/lib/pauseIntent'
import { WriteGate } from '@/lib/writeGate'
import { PlaceCheck } from '@/lib/placeCheck'
import { formatClock, formatTitle, episodeHeader, episodeName } from '@/lib/format'
import {
  getContinue,
  getNextEpisode,
  getOnDeck,
  getPlaybackInfo,
  getPreferences,
  getProgress,
  readSavedProgress,
  listSubtitles,
  measuredBandwidth,
  putPreferences,
  rememberBandwidth,
  reportProgress,
  setWatched,
  startTranscode,
  stopTranscode,
  streamUrl,
  subtitleUrl,
  type DevicePreferences,
  type OnDeckItem,
  type SubtitleTrack,
} from '@/lib/playback'
import { parseVttCues, shiftVtt } from '@/lib/vtt'
import { RestartGate, type RestartContext } from '@/lib/restartGate'
import { BufferFullGuard, forwardBuffer, type UnbufferableRule } from '@/lib/bufferFullGuard'
import { SeekHold, isRealEnd } from '@/lib/upNext'
import { fullscreenTarget } from '@/lib/fullscreen'
import { NextEpisodeLookup } from '@/lib/nextEpisode'
import { useSessionStore } from '@/stores/session'
import type { components } from '@/api/schema'

type MovieDetail = components['schemas']['MediaItemDetail']

const route = useRoute()
const router = useRouter()

// `?hlsdebug` arms the ABR diagnostics on the hls.js instance below. Tested with
// `in` rather than a null check because vue-router parses a valueless flag
// (`?hlsdebug`) as null, not "" — so `!= null` silently ignores the bare form
// that anyone hand-typing a URL will reach for first.
const hlsDebug = computed(() => 'hlsdebug' in route.query)

// hls.js takes an ILogger in place of `debug: true`. Its own logger writes the
// interesting lines (start tier, capability results) through console.debug,
// which Firefox hides by default — so turning debug on looks like it does
// nothing. Route those through console.log instead, while leaving warnings and
// errors at their real severity, and keep a transcript on window.__hlsLog.
//
// Note `trace` is unreachable: hls.js sets `this.trace = noop` and omits it from
// the levels it wires up ("Remove out from list here to hard-disable a
// log-level"). The "Skipped level(s) … not compatible with" line goes through
// it, so the levelSupport() dump below stands in for it.
function hlsDebugLogger() {
  const w = window as unknown as { __hlsLog?: string[] }
  // Append to any existing transcript: a seek or an error recovery builds a new
  // instance, and the interesting evidence is usually what came before it.
  const buf: string[] = w.__hlsLog ?? []
  w.__hlsLog = buf
  const fmt = (a: unknown) => {
    if (typeof a === 'string') return a
    if (a === undefined) return 'undefined'
    try {
      return JSON.stringify(a) ?? String(a)
    } catch {
      return String(a)
    }
  }
  const sink =
    (level: string, out: (msg: string) => void) =>
    (...args: unknown[]) => {
      const line = `[hls:${level}] ${args.map(fmt).join(' ')}`
      // Keep the tail, not the head: on this bug the collapse arrives about a
      // minute in, exactly when a head-biased buffer would already be full.
      buf.push(line)
      if (buf.length > 5000) buf.shift()
      out(line)
    }
  const say = (m: string) => console.log(m)
  return {
    trace: sink('trace', say),
    debug: sink('debug', say),
    log: sink('log', say),
    info: sink('info', say),
    warn: sink('warn', (m) => console.warn(m)),
    error: sink('error', (m) => console.error(m)),
  }
}

// levelSupport summarises what hls.js decided about each rendition's
// decodability. This is the state behind the ABR skip that hls.js only reports
// through its hard-disabled trace level, so it is the one thing a level choice
// can't otherwise be explained by (ARGY-177).
function levelSupport(h: Hls): string {
  return h.levels
    .map((l, i) => {
      const r = l.supportedResult?.decodingInfoResults?.[0]
      const verdict = r ? `supported=${r.supported} smooth=${r.smooth}` : 'unqueried'
      return `${i}:${l.height}p ${verdict}`
    })
    .join(' | ')
}
const session = useSessionStore()
const itemId = String(route.params.id)

const video = ref<HTMLVideoElement | null>(null)
const item = ref<MovieDetail | null>(null)
const playing = ref(false)
const position = ref(0)
const duration = ref(0)
const quality = ref('')
const error = ref('')
const starting = ref(false)
// Seek-bar scrubbing (ARGY-105): while dragging we show a live preview position
// (fill/knob/time follow the pointer) and only commit the seek on release, so a
// transcode isn't restarted on every pointermove. bar is the hit element we
// capture the pointer to, so the drag keeps tracking even off the thin strip.
const bar = ref<HTMLElement | null>(null)
const dragging = ref(false)
const dragTime = ref(0)
const resumeOpen = ref(false)
const resumeFrom = ref(0)
const subtitleTracks = ref<SubtitleTrack[]>([])
const activeSubtitle = ref<string | null>(null)
const subMenuOpen = ref(false)
// The image subtitle currently painted into the video, if any (ARGY-59). It is
// separate from activeSubtitle because it lives on the other side of the
// pipeline: a text track is fetched as WebVTT and drawn by the browser, so it
// changes instantly, while this one is an argument to ffmpeg and changing it
// means restarting the session.
const burnInTrack = ref<string | null>(null)
// True while the session is being restarted to add or drop a burned-in track —
// the picker says so, because this is the one subtitle change that isn't
// instant.
const burnInSwitching = ref(false)
function isBurnIn(trackId: string | null): boolean {
  if (!trackId) return false
  return subtitleTracks.value.find((t) => t.id === trackId)?.burnIn === true
}
const hasBurnInTracks = computed(() => subtitleTracks.value.some((t) => t.burnIn))
// Audio-track selection (ARGY-128). The server now emits one HLS audio rendition
// per source language (ARGY-127); hls.js surfaces them and switches in-session
// with no rebuffer. The manifest NAME is ffmpeg-generated ("audio_N"), so labels
// derive from the track language. preferredAudioLang is the language the viewer
// has settled on (their pick, else the saved pref), reapplied after a transcode
// restart recreates the hls instance. Only shown when there's more than one track.
const audioTracks = ref<{ id: number; label: string; lang: string }[]>([])
const activeAudioTrack = ref(-1)
const audioMenuOpen = ref(false)
// Preferred-language fold (ARGY-154): the server reports the household's
// preferred languages on PlaybackInfo; both pickers show matching tracks by
// default and tuck the rest behind a "More options" expander. The active track
// always stays in the default view, and a file with no preferred-language
// tracks shows everything — the fold is a preference, not a filter.
const preferredLangs = ref<string[]>([])
const subMoreOpen = ref(false)
const audioMoreOpen = ref(false)

function isPreferredLang(lang: string | null | undefined): boolean {
  if (!preferredLangs.value.length) return true
  return preferredLangs.value.includes((lang ?? '').toLowerCase().split('-')[0])
}
const mainSubtitleTracks = computed(() => {
  const main = subtitleTracks.value.filter(
    (t) => isPreferredLang(t.language) || t.id === activeSubtitle.value,
  )
  return main.length ? main : subtitleTracks.value
})
const moreSubtitleTracks = computed(() =>
  subtitleTracks.value.filter((t) => !mainSubtitleTracks.value.includes(t)),
)
const visibleSubtitleTracks = computed(() =>
  subMoreOpen.value
    ? [...mainSubtitleTracks.value, ...moreSubtitleTracks.value]
    : mainSubtitleTracks.value,
)
const mainAudioTracks = computed(() => {
  const main = audioTracks.value.filter(
    (t) => isPreferredLang(t.lang) || t.id === activeAudioTrack.value,
  )
  return main.length ? main : audioTracks.value
})
const moreAudioTracks = computed(() =>
  audioTracks.value.filter((t) => !mainAudioTracks.value.includes(t)),
)
const visibleAudioTracks = computed(() =>
  audioMoreOpen.value
    ? [...mainAudioTracks.value, ...moreAudioTracks.value]
    : mainAudioTracks.value,
)

function toggleSubMenu(): void {
  subMenuOpen.value = !subMenuOpen.value
  subMoreOpen.value = false
}
function toggleAudioMenu(): void {
  audioMenuOpen.value = !audioMenuOpen.value
  audioMoreOpen.value = false
}
const preferredAudioLang = ref<string | null>(null)
// This device's saved playback preferences (subtitle language/on-off), applied
// when tracks load and updated when the viewer changes the subtitle (ARGY-37).
const prefs = ref<DevicePreferences | null>(null)

// Series auto-advance (ARGY-89) + credits-triggered roll-over (ARGY-90): when this
// item is a series episode and the device pref is on, an "Up Next / Play Next"
// card surfaces once the credits window begins and we roll into the next episode a
// few seconds before the file ends — rather than waiting for the hard end-of-file —
// so we don't sit on a black frame. nextEpisode is null for films or the last
// episode. The countdown tracks real remaining time, so it stays accurate and the
// card retracts if the viewer seeks back out of the window.
//
// We don't have real per-file credits markers yet (that needs embedded chapters —
// ARGY-100), so the credits window is heuristic: the last CREDITS_LEAD_SECONDS of
// runtime. creditsStart is the single seam where the chapter-marker follow-up can
// swap this heuristic for a real marker. Manual "Play Next" jumps immediately.
const CREDITS_LEAD_SECONDS = 40

// How long a paused player keeps touching its transcode session. Matches the
// mobile client's pausedKeepaliveLimit (ARGY-259).
const PAUSED_KEEPALIVE_LIMIT_MS = 30 * 60 * 1000
let pausedSince: number | null = null
// How long the card counts down once it opens — a real timer, not a function of
// the playhead (ARGY-207). Deriving it from remaining time only looked right on a
// straight playthrough, where the card happens to open exactly this far ahead of
// the roll-over: seeking into the window handed out whatever was left, down to an
// instant, unexplained jump for anything past it. Playing straight through is
// unchanged — the card still opens 40s out and rolls with ~25s of file left.
const UP_NEXT_COUNTDOWN_SECONDS = 15
const autoAdvance = ref(true)
const nextEpisode = ref<OnDeckItem | null>(null)
// Where the viewer's place stood when this page loaded, so a later Play can tell
// that another device has moved it (ARGY-296). Only the snapshot is taken here;
// the check and its prompt arrive with ARGY-297.
const placeCheck = new PlaceCheck({ getProgress, getContinue, getOnDeck })
// A failed lookup is not "last episode" (ARGY-264): it is retried when a transcode
// restart succeeds, when the playhead enters the credits window, and at `ended`.
const nextLookup = new NextEpisodeLookup<OnDeckItem>({
  fetch: () => getNextEpisode(itemId),
  onResolved: (n) => {
    nextEpisode.value = n
    if (n) void placeCheck.snapshotSeries(n.seriesId)
  },
  onFailure: (err) => console.warn('next-episode lookup failed', err),
})
const upNextOpen = ref(false)
const upNextCountdown = ref(0)
// A seek into the window opens the card but holds the countdown until the viewer
// has played a few seconds from there (ARGY-261). `seekHold` owns the notion of
// "watched into this"; `upNextHeld` mirrors it for the template. The same notion
// gates `ended`, so auto-advance is only ever caused by playing.
const seekHold = new SeekHold()
const upNextHeld = ref(false)
// Milliseconds left on the countdown, and when we last charged it. Real elapsed
// time rather than playback position, because the card has to keep counting after
// the file ends (seek to 0:02 and there is no playback left to measure).
let upNextRemainingMs = 0
let upNextLastTick = 0
let upNextTimer: ReturnType<typeof setInterval> | null = null
// Set when the viewer dismisses the card (or auto-advance is off): suppresses the
// card and the end-of-file roll-over for the rest of this episode.
const upNextCancelled = ref(false)
// Guards against firing the navigation twice (countdown end + ended event).
let advancing = false

// Now-playing header: for a series episode with resolved metadata this reads
// "Show · Episode Title · Season 1, Ep 1"; films and un-matched episodes fall
// back to the humanized flat title (ARGY-134).
const headerTitle = computed(() => {
  const it = item.value
  if (!it) return 'Loading…'
  if (it.seriesTitle && it.seasonNumber != null && it.episodeNumber != null) {
    return episodeHeader(
      it.seriesTitle,
      episodeName(it.episodeTitle),
      it.seasonNumber,
      it.episodeNumber,
    )
  }
  return formatTitle(it.title)
})

const nextEpisodeLabel = computed(() => {
  const n = nextEpisode.value
  if (!n) return ''
  const code = `S${n.seasonNumber} E${n.episodeNumber}`
  return n.title ? `${code} · ${formatTitle(n.title)}` : code
})

// Caption styling (ARGY-43, position ARGY-60), persisted per-device, applied via ::cue.
type CaptionBg = 'translucent' | 'solid' | 'none'
type CaptionPos = 'bottom' | 'raised' | 'higher'
const CAPTION_DEFAULTS = {
  scale: 1,
  color: '#ffffff',
  background: 'translucent' as CaptionBg,
  position: 'raised' as CaptionPos,
}
const CAPTION_SCALES = [
  { v: 0.8, label: 'S' },
  { v: 1, label: 'M' },
  { v: 1.3, label: 'L' },
  { v: 1.6, label: 'XL' },
]
const CAPTION_COLORS = ['#ffffff', '#ffe082', '#80d8ff', '#a5d6a7']
// Vertical placement as a VTTCue.line percentage (0 = top, 100 = bottom). Raised
// is the default — lifted above the control bar so cues stay visible.
const CAPTION_POSITIONS: { v: CaptionPos; label: string; line: number }[] = [
  { v: 'bottom', label: 'Bottom', line: 94 },
  { v: 'raised', label: 'Raised', line: 84 },
  { v: 'higher', label: 'Higher', line: 72 },
]
const captionScale = ref(CAPTION_DEFAULTS.scale)
const captionColor = ref<string>(CAPTION_DEFAULTS.color)
const captionBackground = ref<CaptionBg>(CAPTION_DEFAULTS.background)
const captionPosition = ref<CaptionPos>(CAPTION_DEFAULTS.position)
// The cue.line for the current position preset.
const cueLine = computed(
  () => CAPTION_POSITIONS.find((p) => p.v === captionPosition.value)?.line ?? 84,
)

// A global ::cue rule styled from the prefs above. font-size as a percentage of
// the browser's default cue size keeps it scaling with the video.
const cueCss = computed(() => {
  const bg =
    captionBackground.value === 'none'
      ? 'transparent'
      : captionBackground.value === 'solid'
        ? '#000'
        : 'rgba(0, 0, 0, 0.6)'
  return `::cue{font-size:${Math.round(captionScale.value * 100)}%;color:${captionColor.value};background-color:${bg};}`
})
// The active subtitle is rendered by feeding cues straight into a single
// TextTrack (reused across switches); we track the cues we added so we can
// clear them when changing or turning off subtitles.
let subTrack: TextTrack | null = null
let subCues: VTTCue[] = []
// Chrome auto-hide: controls fade out after a few idle seconds while playing,
// and reappear on any pointer movement.
const controlsVisible = ref(true)
// A remounted player (auto-advance) starts inside a fullscreen it did not request.
const isFullscreen = ref(!!document.fullscreenElement)
let hideTimer: ReturnType<typeof setTimeout> | null = null

// Playback mode + the media offset at which the current source begins. Direct
// play seeks natively (offset stays 0); a transcode seek restarts ffmpeg at the
// new offset, so the HLS timeline's 0 maps to baseOffset in the media.
let mode: 'direct' | 'transcode' = 'direct'
// What this item plays as when nothing is burned in. Burning in an image
// subtitle forces a transcode even for a file that direct-plays, so the original
// answer is kept to restore when the viewer turns the subtitle off again
// (ARGY-59).
let nativeMode: 'direct' | 'transcode' = 'direct'
const baseOffset = ref(0)
// Decides when a progress write must degrade to a keepalive (ARGY-295).
const writeGate = new WriteGate()
const pauseIntent = new PauseIntent()
let directAttached = false
let hls: Hls | null = null
// Set once a fragment has actually completed, which is what makes
// hls.bandwidthEstimate a measurement rather than the configured default
// (ARGY-177). Only then is the estimate worth carrying to the next instance.
let sawFragment = false
let heartbeat: ReturnType<typeof setInterval> | null = null
// True only while a recovery restart is actually in flight, so a second fatal
// error arriving mid-restart is dropped as a duplicate rather than racing a
// second teardown. Cleared when startTranscodeAt settles, success or not —
// whether the new session is any good is recoveryAttempts' question.
let recovering = false
// Absolute media position the in-flight recovery restarted from. Playing PAST it
// is the only thing that distinguishes a session that works from one that is
// dying, and it is what re-arms recovery for a future reap.
//
// Two cheaper signals have now been tried and both were wrong, in the same way:
// they fire on a restart that is about to fail. `play` fires when playback is
// *requested*, before a frame decodes (ARGY-220). FRAG_BUFFERED fires when bytes
// reach the buffer, which happens even when the MediaSource is already erroring —
// segment 0 appends cleanly and only then does the decoder give up (ARGY-223).
let recoveryFrom = 0
// Consecutive recoveries that never produced forward playback. `recovering` alone
// cannot bound the loop: it only prevents re-entry while a restart is in flight,
// so anything that clears it re-arms an unlimited number of attempts. This counter
// is the backstop that does not depend on choosing the right signal — which is
// worth having, because the last two choices cost a production incident each.
let recoveryAttempts = 0
// Two, not one: the reaped-session case (ARGY-107) legitimately needs a retry, and
// a second covers a reap landing during the first. Beyond that a failure is not
// transient and retrying it is just load.
const maxRecoveryAttempts = 2
// Forward progress worth believing. Long enough not to trip on a timeupdate that
// fires while the element settles at the seek target, short enough that a stream
// which really is playing clears it within the first second.
const recoveryProgressSeconds = 0.5

// resetRecovery gives a deliberately-started stream a clean retry budget, marking
// `from` as the position it has to beat to count as playing. Called from the
// viewer-driven entry points only — never from the recovery path itself, which
// would defeat the cap it exists to enforce.
function resetRecovery(from: number): void {
  recovering = false
  recoveryAttempts = 0
  recoveryFrom = from
}
let transcodeSessionId = ''
// Set once this browser has failed to buffer a copy of this item (ARGY-355).
// From then on every start for the item asks the server to re-encode: the seek,
// the burn-in switch and the reaped-session recovery all go through
// startTranscodeAt, and none of them should be handed the copy again. It is
// never cleared: the player is mounted per item, so it lasts exactly as long as
// the item does, and a reload starts over with the copy.
let forceTranscode = false
// Serialises transcode restarts so a seek landing mid-restart supersedes it
// rather than racing it (ARGY-260). While one is in flight `gate.pending` is the
// seek target and `baseOffset` still describes the source that is being replaced.
const gate = new RestartGate()
// Absolute media position: the seek target while a restart is in flight, else
// the committed offset plus the element's own clock.
function mediaPosition(el: HTMLVideoElement): number {
  const p = gate.pending
  return p !== null ? p : baseOffset.value + el.currentTime
}

// What the fill/knob render: the drag preview while scrubbing, otherwise live time.
const displayTime = computed(() => (dragging.value ? dragTime.value : position.value))
const displayPct = computed(() => (duration.value ? (displayTime.value / duration.value) * 100 : 0))
const remaining = computed(() => Math.max(0, duration.value - position.value))
// Start of the credits window (ARGY-90). Heuristic for now — the last
// CREDITS_LEAD_SECONDS of runtime — but isolated here so ARGY-100 can replace it
// with a real chapter marker without touching the roll-over logic below.
const creditsStart = computed(() =>
  duration.value ? Math.max(0, duration.value - CREDITS_LEAD_SECONDS) : 0,
)
const inCredits = computed(() => duration.value > 0 && position.value >= creditsStart.value)
const backdrop = computed(() =>
  posterStyle(item.value?.backdropUrl ?? item.value?.posterUrl, item.value?.title ?? ''),
)

onMounted(async () => {
  // The saved position is read strictly (ARGY-334): a failed read is not "no
  // history". An explicit ?start never needs it, so it is neither waited on nor
  // failed by it.
  const wantStart = route.query.start != null
  let progressFailure: unknown = null
  const [{ data }, progress, playback, devicePrefs] = await Promise.all([
    api.GET('/api/v1/items/{itemId}', { params: { path: { itemId } } }),
    wantStart
      ? Promise.resolve(null)
      : readSavedProgress(itemId).catch((e: unknown) => {
          progressFailure = e
          return null
        }),
    getPlaybackInfo(itemId).catch(() => null),
    getPreferences().catch(() => null),
  ])
  item.value = data ?? null
  if (progressFailure) {
    // Don't start at 0:00 and don't report a position: either would overwrite
    // the real place. The existing error overlay stays up until the viewer goes
    // back and opens the title again, which reads the position afresh.
    error.value = describeLoadError(progressFailure)
    return
  }
  writeGate.seed(progress)
  preferredLangs.value = playback?.preferredLanguages ?? []
  prefs.value = devicePrefs
  preferredAudioLang.value = devicePrefs?.audioLanguage ?? null
  if (devicePrefs) {
    captionScale.value = devicePrefs.captionScale ?? CAPTION_DEFAULTS.scale
    captionColor.value = devicePrefs.captionColor ?? CAPTION_DEFAULTS.color
    captionBackground.value =
      (devicePrefs.captionBackground as CaptionBg) ?? CAPTION_DEFAULTS.background
    captionPosition.value = (devicePrefs.captionPosition as CaptionPos) ?? CAPTION_DEFAULTS.position
  }
  // Default ON: only an explicit false disables auto-advance. If it's off there's
  // no point asking the server for the next episode.
  autoAdvance.value = devicePrefs?.seriesAutoAdvance ?? true
  if (autoAdvance.value) {
    void nextLookup.load()
  }

  // Subtitle tracks load in the background; an OpenSubtitles search can take a
  // moment and shouldn't hold up playback. Once they arrive, auto-enable the
  // viewer's preferred subtitle language for this device (ARGY-37).
  void listSubtitles(itemId)
    .then((t) => {
      subtitleTracks.value = t
      applyPreferredSubtitle()
    })
    .catch(() => {})

  const el = video.value
  if (!el) return

  // The true total runtime comes from the catalog; an HLS event playlist only
  // knows the encoded-so-far length, so never trust el.duration for transcodes.
  duration.value = item.value?.durationSeconds ?? 0
  nativeMode = playback && !playback.directPlay ? 'transcode' : 'direct'
  mode = nativeMode
  bindVideo(el)

  // Intent from the entry point: ?resume jumps straight to the saved position,
  // ?start forces the beginning, and a bare /player asks (only when there's
  // history). So "Resume"/Continue-Watching links resume silently, while a plain
  // "Play" still offers the choice.
  const wantResume = route.query.resume != null
  const hasHistory = !!(progress && !progress.watched && progress.positionSeconds > 5)

  if (hasHistory && wantResume) {
    await playFrom(progress!.positionSeconds)
  } else if (hasHistory && !wantStart) {
    resumeFrom.value = progress!.positionSeconds
    resumeOpen.value = true
    // Ready the direct-play source so resume is instant; defer a transcode until
    // the user picks an offset so we encode from there (server-side seek).
    if (mode === 'direct') attachDirect(el)
  } else {
    await playFrom(0)
  }
})

// playFrom begins playback at an absolute media offset (seconds).
async function playFrom(offset: number): Promise<void> {
  const el = video.value
  if (!el) return
  // A deliberate start — first play, a resume choice, or an auto-advance into
  // the next episode — is a fresh subject, so it gets a fresh retry budget. The
  // cap exists to stop one broken stream looping, not to hold a spent count
  // against whatever the viewer plays next in the same mounted player.
  resetRecovery(offset)
  pauseIntent.start()
  if (mode === 'direct') {
    attachDirect(el)
    baseOffset.value = 0
    el.currentTime = offset
    void el.play().catch(() => {})
  } else {
    await startTranscodeAt(el, offset)
  }
}

function attachDirect(el: HTMLVideoElement): void {
  if (directAttached) return
  el.src = streamUrl(itemId)
  directAttached = true
}

// startTranscodeAt (re)starts a server-side transcode encoding from offset, then
// feeds the playlist to hls.js (per-device token on every request) and plays,
// unless the viewer had paused.
// The HLS timeline's 0 corresponds to baseOffset in the media.
async function startTranscodeAt(el: HTMLVideoElement, offset: number): Promise<void> {
  await gate.run(offset, {
    getSessionId: () => transcodeSessionId,
    setSessionId: (id) => {
      transcodeSessionId = id
    },
    begin: () => {
      if (hls) {
        // Carry the measured throughput across the restart. Every seek and every
        // auto-advance destroys the instance, and a fresh one would otherwise go
        // back to seeding from the manifest — re-learning a slow link from scratch
        // at the top rung, once per restart (ARGY-177). Gated on a fragment having
        // completed: with no samples hls.bandwidthEstimate returns the configured
        // default, and carrying *that* would suppress the manifest seed for the
        // rest of the session and pin playback to the lowest rung.
        if (sawFragment) rememberBandwidth(hls.bandwidthEstimate)
        hls.destroy()
        hls = null
        sawFragment = false
      }
      starting.value = true
    },
    // Awaited before the replacement starts (ARGY-220): session ids are
    // deterministic in (account, item, floor(startAt), encoder, codec, method)
    // and the server *joins* a live session with a matching id, so a restart at
    // the same offset would otherwise POST, rejoin the very session this DELETE
    // is still in flight to destroy, and be killed by it. The gate also makes a
    // second restart wait on this one's stop (ARGY-260).
    stop: (id) => stopTranscode(id),
    start: (o) => startTranscode(itemId, o, burnInTrack.value, forceTranscode),
    probe: (url, cancelled) => waitForPlaylist(url, cancelled),
    attach: (sess, ctx) => attachTranscode(el, sess, ctx),
    commit: (o) => {
      baseOffset.value = o
    },
    fail: (reason) => {
      error.value =
        reason === 'start'
          ? "Couldn't start transcoding this title. The server may be at capacity."
          : reason === 'slow'
            ? 'The transcoder is taking too long to start. Please try again.'
            : 'This stream could not be played.'
    },
    settle: () => {
      starting.value = false
      // The restart is no longer in flight, whatever came of it. `recovering`
      // means exactly that and nothing more — whether the new session is any GOOD
      // is `recoveryAttempts`' question, and it is only answered by playback
      // actually advancing. Leaving this set until progress would conflate the two:
      // the next fatal error would find `recovering` still true, skip the attempt
      // it was owed, and surface the terminal message after one try instead of the
      // cap (ARGY-223 review). Only the winning restart gets here, so a superseded
      // one can't clear it under the live one (ARGY-260).
      recovering = false
      // The server just answered a whole restart: if the next-episode lookup
      // failed earlier, now is the time to ask again (ARGY-264).
      if (!error.value && autoAdvance.value && nextLookup.failed) void nextLookup.load()
    },
  })
}

// attachTranscode feeds a ready session to the element. Returns true when it
// will commit the new offset itself, once hls.js has actually attached the
// source (so the old source's clock is never added to the new offset).
function attachTranscode(
  el: HTMLVideoElement,
  sess: { playlistUrl: string; method: string },
  ctx: RestartContext,
): boolean {
  if (Hls.isSupported()) {
    const mine = new Hls({
      // Each transcode is encoded *from* the requested offset (HLS-timeline 0 ==
      // baseOffset in the media), so playback must always begin at position 0.
      // The transcoder emits an `event` playlist (no ENDLIST while encoding), which
      // hls.js otherwise treats as live and joins at the live edge — and a fast
      // remux-copy races so far ahead that the edge can be minutes in, dropping a
      // fresh play deep into the episode (ARGY-103). Pin the start explicitly.
      startPosition: 0,
      // Let hls.js seed its bandwidth estimate from the manifest's top rung
      // (ARGY-177). On manifest load it seeds with
      // min(firstLevelBitrate, abrEwmaDefaultEstimateMax); both server ladders
      // are widest-first, so firstLevelBitrate *is* the top rung — but the
      // default 5 Mbps ceiling sits under every 4K rung (~17.7 Mbps), which
      // made 2160p unreachable at startup on *any* connection, however fast.
      // Playback opened at 1080p, dropped to 720p on the first fragment, and
      // only climbed back once the running average crawled past the top rung on
      // a diet of small low-rung segments. Raising the ceiling keeps the seed
      // derived from whatever the server actually advertised, instead of
      // hardcoding a copy of the ladder here; it is not a claim about the link.
      abrEwmaDefaultEstimateMax: 50_000_000,
      // Once we've measured this link, that beats anything derived: supplying
      // abrEwmaDefaultEstimate is also what suppresses the seeding above (hls.js
      // guards it on `userConfig.abrEwmaDefaultEstimate === undefined`).
      ...(measuredBandwidth() ? { abrEwmaDefaultEstimate: measuredBandwidth() } : {}),
      // Deliberately NOT setting capLevelToPlayerSize. Sizing quality to the
      // video element sounds thrifty, but people watch this windowed and still
      // want the resolution they chose to store — letting a window heuristic
      // silently downgrade a 4K source is the opposite of what a self-hosted
      // library is for. A genuinely constrained link is still handled, by
      // measurement rather than by guessing from geometry.
      // Buffer aggressively. The server transcodes far ahead of the playhead (no
      // realtime throttle) and won't reap a live session with a full buffer, so the
      // only thing capping look-ahead is hls.js's conservative defaults (30s /
      // 60MB). A remux is a single video rendition with nothing to fall back to,
      // and even a laddered transcode is cheaper to ride out than to downshift,
      // so a deep buffer is our first defense against a bandwidth dip on remote
      // links — which matters more now that playback can open at the top rung:
      // a slow client can't abandon its first fragment until the next playlist
      // reload (~one target duration) and half that fragment's duration have
      // passed, so the buffer is what covers the gap. Fetch 60s ahead to start
      // and let it grow to a 500MB ceiling as size permits — that's ~50 min of a
      // 1.3 Mbps stream but only ~4 min of a 4K rung, so the time ceiling above
      // is what binds on low bitrates and the byte ceiling on high ones. A pause
      // naturally fills to the cap. backBufferLength bounds the memory retained
      // behind the playhead.
      maxBufferLength: 60,
      maxMaxBufferLength: 3000,
      maxBufferSize: 500_000_000,
      backBufferLength: 60,
      // Stop hls.js from declaring our HEVC renditions undecodable on a
      // user-agent hunch (ARGY-177). Its media-capabilities gate never asks
      // the browser about HEVC on Windows Firefox — `getMediaDecodingInfo`
      // short-circuits to supported/smooth/powerEfficient = false purely from
      // the UA string. findBestLevel then skips every level whose result says
      // `smooth === false`, so ABR walks the whole ladder down to the lowest
      // rung no matter what: observed stepping 2160p → 1080p → 720p with
      // 175 Mbps measured and no cap set. It resolves asynchronously, so
      // playback runs at the top rung for a minute and *then* collapses, which
      // is what made it look like a bandwidth problem for so long.
      //
      // Disabling the gate is safe here because we already answer this
      // question better: `supportsHevc()` probes MediaSource.isTypeSupported
      // and the server only emits HEVC when the client said yes — a measured
      // answer rather than a UA guess. That same browser also reports
      // `smooth: true` for these exact configurations when asked directly.
      // The flag has exactly one consumer, this ABR gate; the only other
      // capability path is SUPPLEMENTAL-CODECS, which we never emit.
      useMediaCapabilities: false,
      // `?hlsdebug` on a /player URL turns on hls.js's own logging. Which
      // rendition it picks, and why, is otherwise invisible from the outside:
      // the server log shows which rung was *fetched*, but not the estimate or
      // the cap behind the choice. Off by default — this is noisy.
      debug: hlsDebug.value ? hlsDebugLogger() : false,
      xhrSetup: (xhr) => {
        const t = getToken()
        xhr.setRequestHeader(CLIENT_HEADER, CLIENT_ID)
        if (t) xhr.setRequestHeader('Authorization', `Bearer ${t}`)
      },
    })
    hls = mine
    // Commit the restart's offset only once this source is actually on the
    // element, not when the seek was asked for: until then the element's clock
    // still belongs to the old source and adding it to the new offset made the
    // scrub bar flash newOffset + oldPosition (ARGY-260).
    mine.on(Hls.Events.MEDIA_ATTACHED, () => {
      if (hls === mine) ctx.commit()
    })
    if (hlsDebug.value) {
      // Park the instance so levels/estimate/capping can be inspected live.
      ;(window as unknown as { __hls?: Hls }).__hls = hls
    }
    // A completed fragment is what turns hls.bandwidthEstimate from the
    // configured default into a measurement worth carrying forward.
    // One guard per instance: its counts describe this source's fragments.
    const bufferFull = new BufferFullGuard()
    hls.on(Hls.Events.FRAG_BUFFERED, (_e, data) => {
      bufferFull.noteBuffered(data.frag.type, data.frag.sn)
      sawFragment = true
      // NB: this deliberately does NOT re-arm recovery. A fragment reaching the
      // buffer says nothing about whether it can be decoded — see recoveryFrom.
    })
    hls.on(Hls.Events.LEVEL_SWITCHED, (_e, data) => {
      if (!hlsDebug.value || !hls) return
      const l = hls.levels[data.level]
      console.log(
        `[argosy] level -> ${l?.height}p @ ${l?.bitrate}` +
          ` | estimate ${Math.round(hls.bandwidthEstimate / 1000)}kbps` +
          ` | measured ${sawFragment}` +
          ` | cap ${hls.autoLevelCapping} | player ${el.clientWidth}x${el.clientHeight}@${window.devicePixelRatio}` +
          `\n[argosy] levels: ${levelSupport(hls)}`,
      )
    })
    hls.on(Hls.Events.MANIFEST_PARSED, () => {
      refreshAudioTracks()
      if (pauseIntent.shouldPlay) void el.play().catch(() => {})
    })
    // Renditions can be (re)declared after the initial manifest, and hls.js may
    // switch on its own; keep the list + active marker in sync either way.
    hls.on(Hls.Events.AUDIO_TRACKS_UPDATED, () => refreshAudioTracks())
    hls.on(Hls.Events.AUDIO_TRACK_SWITCHED, (_e, data) => {
      activeAudioTrack.value = data.id
    })
    hls.on(Hls.Events.ERROR, (_e, data) => {
      // A refused append is never fatal to hls.js, which drops the fragment and
      // loads it again without limit. Ask the guard whether this one can ever
      // get in, before the non-fatal return below throws the event away
      // (ARGY-355).
      if (data.details === Hls.ErrorDetails.BUFFER_FULL_ERROR && !data.fatal) {
        if (hls !== mine || ctx.isStale() || !data.frag) return
        const rule = bufferFull.noteBufferFull({
          parent: data.parent ?? '',
          sn: data.frag.sn,
          bytes: data.frag.stats.loaded,
          forwardBuffer: forwardBuffer(el.buffered, el.currentTime),
        })
        if (rule) {
          giveUpOnFragment(el, mine, ctx, sess.method, rule, data.frag.sn, data.frag.stats.loaded)
        }
        return
      }
      if (!data.fatal || hls !== mine || ctx.isStale()) return
      // The idle reaper purges a transcode session that went quiet (e.g. a long
      // pause), so its next segment 404s. Rather than dying, restart the
      // transcode from the current position and keep playing (ARGY-107).
      //
      // The two flags answer different questions and are kept apart on purpose.
      // `recovering` is "a restart is already in flight", so a second fatal
      // arriving in the same tick — two renditions failing together, say — is a
      // duplicate to drop, NOT a reason to give up on an attempt still running.
      // `recoveryAttempts` is "how many restarts has this stream had without
      // ever playing", and it alone decides when to stop, because it is the one
      // that cannot be cleared by anything short of real forward progress.
      const v = video.value
      if (mode === 'transcode' && v) {
        if (recovering) return
        if (recoveryAttempts < maxRecoveryAttempts) {
          recovering = true
          recoveryAttempts++
          const pos = mediaPosition(v)
          recoveryFrom = pos
          // Defer so we don't tear down hls inside its own error callback.
          setTimeout(() => void startTranscodeAt(v, pos), 0)
          return
        }
        // Worth saying out loud: a give-up is the one moment where the console
        // is the only record that this happened at all. Server-side visibility
        // needs ARGY-219.
        console.warn(
          `[argosy] giving up after ${recoveryAttempts} recovery attempts without playback`,
        )
      }
      error.value = 'This stream could not be played.'
    })
    mine.loadSource(sess.playlistUrl)
    mine.attachMedia(el)
    reapplySubtitle()
    return true
  } else {
    // Native-HLS browsers (iOS Safari) can't set an Authorization header on a
    // bare <video> src; token-in-URL support is a follow-up.
    el.src = sess.playlistUrl
    if (pauseIntent.shouldPlay) void el.play().catch(() => {})
    reapplySubtitle()
    return false
  }
}

// giveUpOnFragment acts on the guard's verdict that a fragment can never be
// buffered (ARGY-355).
//
// A copy is replaced by a re-encode of the same item from where the viewer is:
// a re-encode cuts its own short GOPs under a rate cap, so its segments are a
// few megabytes whatever the source does. The restart is from the playhead, not
// from the fragment — hls.js loads ahead, so the verdict usually arrives while
// there is still some of the copy buffered, and that is dropped with it.
//
// A stream that is already a re-encode has nowhere further to go. Asking for
// the same re-encode again would only repeat the failure, so the player stops
// and says so. That is decided on the session's own method as well as on the
// flag: an item re-encoded for its codec or a burned-in subtitle never had the
// flag set, and is just as much at the end of the road.
//
// Deferred, like the fatal-error recovery, so hls.js is not torn down inside
// its own error callback — and re-checked on the other side, because a seek
// can take over in between. The guard answers once per instance, so a second
// refused append landing before this runs cannot queue a second one.
function giveUpOnFragment(
  el: HTMLVideoElement,
  mine: Hls,
  ctx: RestartContext,
  method: string,
  rule: UnbufferableRule,
  sn: number | string,
  bytes: number,
): void {
  const terminal = forceTranscode || method === 'transcode'
  // The console is the only client-side record; the server logs the restart's
  // decision line, and its own warning if a client ever loops regardless.
  console.warn(
    `[argosy] fragment ${sn} (${bytes} bytes) cannot be buffered (${rule} rule); ` +
      (terminal ? 'already a re-encode, giving up' : 'restarting as a re-encode'),
  )
  setTimeout(() => {
    if (hls !== mine || ctx.isStale()) return
    if (!terminal) {
      forceTranscode = true
      void startTranscodeAt(el, mediaPosition(el))
      return
    }
    // Destroying the instance is what stops the fetching: hls.js would carry
    // on behind the error message otherwise.
    mine.destroy()
    hls = null
    sawFragment = false
    const id = transcodeSessionId
    transcodeSessionId = ''
    if (id) void stopTranscode(id).catch(() => {})
    error.value = 'This stream could not be played.'
  }, 0)
}

// waitForPlaylist polls the master playlist until ffmpeg has written it (the
// endpoint returns 503 until then), giving the encoder time to warm up.
async function waitForPlaylist(url: string, cancelled: () => boolean): Promise<boolean> {
  const token = getToken()
  const headers: HeadersInit = {
    [CLIENT_HEADER]: CLIENT_ID,
    ...(token ? { Authorization: `Bearer ${token}` } : {}),
  }
  for (let i = 0; i < 40; i++) {
    // Superseded by a newer seek: stop polling a session that is being replaced.
    if (cancelled()) return false
    try {
      const r = await fetch(url, { headers })
      if (r.ok) return true
      if (r.status !== 503) return false
    } catch {
      return false
    }
    await new Promise((res) => setTimeout(res, 500))
  }
  return false
}

onBeforeUnmount(() => {
  // A paused player that has not moved since its last accepted write must not
  // write on the way out (Back from a stale pause): keepalive instead (ARGY-295).
  flush(false, true)
  if (heartbeat) clearInterval(heartbeat)
  if (upNextTimer) clearInterval(upNextTimer)
  if (hideTimer) clearTimeout(hideTimer)
  removeSubtitleEl()
  gate.cancel()
  if (hls) hls.destroy()
  if (transcodeSessionId) void stopTranscode(transcodeSessionId).catch(() => {})
  const el = video.value
  if (el) {
    el.pause()
    el.removeAttribute('src')
    el.load()
  }
})

function bindVideo(el: HTMLVideoElement): void {
  el.addEventListener('loadedmetadata', () => {
    if (!duration.value) duration.value = el.duration || 0
    updateQuality(el)
  })
  // Fires when the decoded resolution changes (e.g. hls.js switches level).
  el.addEventListener('resize', () => updateQuality(el))
  el.addEventListener('timeupdate', () => {
    // Mid-restart the element's clock belongs to the source being replaced.
    position.value = mediaPosition(el)
    // Playing past where the recovery restarted from is the proof that the new
    // session actually decodes, so this is what re-arms recovery for a future
    // reap (ARGY-107) and clears the attempt count. Compared in absolute media
    // position because a restart resets el.currentTime to 0 and moves baseOffset
    // — currentTime alone would look like it went backwards every time.
    if (recoveryAttempts > 0 && position.value > recoveryFrom + recoveryProgressSeconds) {
      recovering = false
      recoveryAttempts = 0
    }
    if (seekHold.noteProgress(position.value) && upNextOpen.value) {
      // The hold just lifted: the full countdown starts now.
      upNextRemainingMs = UP_NEXT_COUNTDOWN_SECONDS * 1000
      upNextCountdown.value = UP_NEXT_COUNTDOWN_SECONDS
      upNextLastTick = Date.now()
      upNextHeld.value = false
    }
    maybeUpNext()
  })
  el.addEventListener('play', () => {
    playing.value = true
    pausedSince = null
    pauseIntent.notePlay()
    writeGate.finishedHere = false
    // NB: recovery is re-armed by forward progress in `timeupdate`, not here.
    // `play` fires when playback is *requested*, which a restart always does, so
    // clearing the flag here re-armed the guard before a frame decoded (ARGY-220).
    poke()
  })
  el.addEventListener('pause', () => {
    playing.value = false
    pausedSince = Date.now()
    pauseIntent.notePause(el.ended)
    // Paused → keep the controls up so they're there when you come back.
    controlsVisible.value = true
    if (hideTimer) clearTimeout(hideTimer)
    flush()
  })
  el.addEventListener('seeked', () => {
    flush()
    // A seek is a fresh decision about where you are, so the card starts over:
    // drop it and let maybeUpNext re-open it — with a full countdown — if the new
    // position is still inside the window (ARGY-207).
    closeUpNext()
    maybeUpNext()
  })
  el.addEventListener('ended', () => {
    // An `ended` with no real playback since the last seek is the echo of a seek
    // past the end, not the media finishing: mark nothing, roll nothing (ARGY-261).
    // Unless the playhead really is at the end, in which case the countdown that
    // was held on the card now runs.
    if (seekHold.held) {
      if (!isRealEnd(mediaPosition(el), duration.value)) return
      upNextHeld.value = false
    }
    if (writeGate.mayMarkWatched()) {
      writeGate.finishedHere = true
      void setWatched(itemId, true).catch(() => {})
    }
    // Roll into the next episode unless the viewer opted out (pref off or card
    // dismissed). Otherwise we leave the player on the finished episode.
    //
    // Not while the card is up: the countdown owns the roll-over, and seeking
    // into the last seconds must still buy a full 15s to answer rather than
    // advancing the instant the file stops. The card sits over the final frame
    // until it expires.
    if (autoAdvance.value && nextEpisode.value && !upNextCancelled.value && !upNextOpen.value) {
      advance()
    } else if (
      autoAdvance.value &&
      !nextEpisode.value &&
      nextLookup.failed &&
      !upNextCancelled.value
    ) {
      // The lookup failed earlier: one last try so a real end can still roll over.
      void nextLookup.load(true).then(() => {
        if (nextEpisode.value && !upNextCancelled.value && !upNextOpen.value) advance()
      })
    }
  })
  el.addEventListener('error', () => {
    // hls.js surfaces its own errors; only flag native-element failures.
    if (!hls) error.value = 'This stream could not be played.'
  })
  // Throttled heartbeat while open. While playing, report progress; while paused,
  // still send a keepalive if the tab is visible so the idle reaper doesn't purge
  // the session out from under the viewer (ARGY-107). Hidden/closed tabs fall
  // through to the reaper and rely on the on-resume recovery above. The keepalive
  // stops after PAUSED_KEEPALIVE_LIMIT_MS (mobile's pausedKeepaliveLimit) so a tab
  // left paused overnight doesn't hold an ffmpeg session; playing again resumes the
  // heartbeat, and a session reaped meanwhile goes through the same recovery.
  heartbeat = setInterval(() => {
    if (!el.paused) {
      flush()
    } else if (document.visibilityState === 'visible') {
      pausedSince ??= Date.now()
      if (Date.now() - pausedSince < PAUSED_KEEPALIVE_LIMIT_MS) flush(true)
    }
  }, 10000)
}

// updateQuality derives a friendly label from the currently decoded resolution
// (reflects the live hls.js variant, or the file for direct play).
function updateQuality(el: HTMLVideoElement): void {
  const h = el.videoHeight
  if (!h) return
  quality.value = h >= 2160 ? '4K' : `${h}p`
}

// keepalive marks a paused player's ping: it touches the transcode session but
// the server stores no position, so the stale pause position cannot overwrite
// progress another device saved meanwhile (ARGY-289).
//
// writeGate may downgrade any write to a keepalive (placeHold, or an unchanged
// paused position on unmount) so a stale place is never stored (ARGY-295).
function flush(keepalive = false, unmount = false): void {
  const el = video.value
  const pos = el ? mediaPosition(el) : baseOffset.value
  if (pos <= 0) return
  const ka = keepalive || writeGate.keepaliveFor(pos, { paused: el ? el.paused : true, unmount })
  void reportProgress(itemId, pos, duration.value || undefined, ka)
    .then((state) => {
      if (!ka) writeGate.accept(pos, state)
    })
    .catch(() => {})
}

// maybeUpNext drives the "Up Next / Play Next" card: it appears once playback
// enters the credits window and retracts if the viewer seeks back out of it —
// credits-triggered rather than waiting for the 'ended' event (ARGY-90). The
// viewer can jump immediately with Play Next or opt out with Cancel.
function maybeUpNext(): void {
  // Entering the window with a failed lookup retries it (ARGY-264); the lookup's
  // own spacing and cap keep the per-tick call from becoming a storm.
  if (autoAdvance.value && !nextEpisode.value && nextLookup.failed && inCredits.value) {
    // Re-run only if the lookup actually found something: a gated load() resolves
    // immediately with nothing changed, and chaining on that would loop forever.
    void nextLookup.load().then(() => {
      if (nextEpisode.value) maybeUpNext()
    })
  }
  if (!autoAdvance.value || !nextEpisode.value || upNextCancelled.value || advancing) return
  if (!duration.value) return
  if (inCredits.value) {
    if (!upNextOpen.value) openUpNext()
  } else if (upNextOpen.value) {
    closeUpNext()
  }
}

// openUpNext shows the card and charges the countdown, always from full. The
// window is where the prompt is warranted; how long you get to answer it is not
// the window's business (ARGY-207).
function openUpNext(): void {
  upNextOpen.value = true
  upNextHeld.value = seekHold.held
  upNextRemainingMs = UP_NEXT_COUNTDOWN_SECONDS * 1000
  upNextCountdown.value = UP_NEXT_COUNTDOWN_SECONDS
  upNextLastTick = Date.now()
  if (upNextTimer) clearInterval(upNextTimer)
  upNextTimer = setInterval(tickUpNext, 250)
}

function closeUpNext(): void {
  upNextOpen.value = false
  if (upNextTimer) {
    clearInterval(upNextTimer)
    upNextTimer = null
  }
}

// tickUpNext burns the countdown down in real time, but holds while the viewer
// has playback paused — the old position-derived countdown froze on pause for
// free, and losing that would roll the episode over while they were away.
//
// A finished file reads as paused too, so `ended` is excluded from the hold:
// after a seek into the last couple of seconds the countdown is the only thing
// left running, and freezing it would strand the card forever.
function tickUpNext(): void {
  const now = Date.now()
  const elapsed = now - upNextLastTick
  upNextLastTick = now
  // Held by a seek (ARGY-261): the full countdown starts when the hold lifts.
  const el = video.value
  if (seekHold.held && !el?.ended) return
  if (el && el.paused && !el.ended) return
  upNextRemainingMs -= elapsed
  upNextCountdown.value = Math.max(1, Math.ceil(upNextRemainingMs / 1000))
  if (upNextRemainingMs <= 0) advance()
}

// advance rolls into the next episode, resuming from its own saved position (or
// the top). Guarded so the countdown and the ended event can't double-fire it.
function advance(): void {
  const next = nextEpisode.value
  if (advancing || !next) return
  advancing = true
  closeUpNext()
  flush()
  // Replace (not push) so chaining through episodes doesn't stack player routes
  // on history — otherwise "back" walks into a previously-played episode (ARGY-108).
  // Carry ?hlsdebug through the hand-off: the estimate is re-seeded on every
  // remount, so the transition itself is worth being able to watch.
  const q: Record<string, string> = { resume: '1' }
  if (hlsDebug.value) q.hlsdebug = ''
  void router.replace({ name: 'player', params: { id: next.id }, query: q })
}

// playNext skips the rest of the credits/countdown and jumps straight to the
// next episode (ARGY-90).
function playNext(): void {
  advance()
}

// cancelUpNext dismisses the card and suppresses auto-advance for the remainder
// of this episode, leaving the player on the finished episode at the end.
function cancelUpNext(): void {
  closeUpNext()
  upNextCancelled.value = true
}

// poke reveals the controls and schedules them to hide again after an idle
// stretch — but only while actually playing and with no menu/prompt open.
function poke(): void {
  controlsVisible.value = true
  if (hideTimer) clearTimeout(hideTimer)
  hideTimer = setTimeout(() => {
    if (playing.value && !subMenuOpen.value && !audioMenuOpen.value && !resumeOpen.value)
      controlsVisible.value = false
  }, 4000)
}

function togglePlay(): void {
  poke()
  const el = video.value
  if (!el) return
  if (pauseIntent.press(playing.value) === 'play') {
    // Mid-restart the element has no source yet, so its events may not say so.
    if (gate.inFlight) playing.value = true
    void el.play().catch(() => {})
  } else {
    playing.value = false
    el.pause()
  }
}

// timeFromPointer maps a horizontal pointer position to an absolute media time,
// clamped to the bar's extent.
function timeFromPointer(clientX: number): number {
  const el = bar.value
  if (!el || !duration.value) return 0
  const rect = el.getBoundingClientRect()
  const ratio = rect.width ? (clientX - rect.left) / rect.width : 0
  return Math.max(0, Math.min(1, ratio)) * duration.value
}

// Drag-to-scrub (ARGY-105). pointerdown captures the pointer to the bar so the
// drag keeps tracking even when the cursor drifts vertically off the thin strip;
// pointermove updates a live preview; pointerup commits the seek once (reusing
// seekTo, which handles direct-play vs transcode-restart). A plain click is just
// a down+up with no move, so it seeks to that spot too.
function onScrubDown(e: PointerEvent): void {
  if (!duration.value) return
  dragging.value = true
  dragTime.value = timeFromPointer(e.clientX)
  ;(e.currentTarget as HTMLElement).setPointerCapture(e.pointerId)
  poke()
}
function onScrubMove(e: PointerEvent): void {
  if (!dragging.value) return
  dragTime.value = timeFromPointer(e.clientX)
  poke()
}
function onScrubUp(e: PointerEvent): void {
  if (!dragging.value) return
  dragging.value = false
  const t = timeFromPointer(e.clientX)
  ;(e.currentTarget as HTMLElement).releasePointerCapture?.(e.pointerId)
  void seekTo(t)
}

// Keyboard scrubbing for the focused slider. Arrows nudge ±10s (mirroring the
// transport buttons); Home/End jump to the ends. stopPropagation keeps the
// window-level arrow handler from also firing and double-skipping.
function onBarKey(e: KeyboardEvent): void {
  if (!duration.value) return
  if (e.key === 'ArrowLeft') skip(-10)
  else if (e.key === 'ArrowRight') skip(10)
  else if (e.key === 'Home') void seekTo(0)
  else if (e.key === 'End') void seekTo(duration.value)
  else return
  e.preventDefault()
  e.stopPropagation()
  poke()
}

function skip(delta: number): void {
  void seekTo(position.value + delta)
}

// seekTo seeks to an absolute media time. Direct play seeks natively; a
// transcode seek stays native when the target is already encoded/buffered,
// otherwise restarts ffmpeg from the new offset.
async function seekTo(t: number): Promise<void> {
  const el = video.value
  if (!el) return
  t = Math.max(0, duration.value ? Math.min(duration.value, t) : t)
  seekHold.noteSeek()
  if (mode === 'direct') {
    el.currentTime = t
    return
  }
  const rel = t - baseOffset.value
  // A restart in flight means the element is mid-swap and its seekable range
  // belongs to the old source: always take the restart path (ARGY-260).
  const buffered = el.seekable.length ? el.seekable.end(el.seekable.length - 1) : 0
  if (!gate.inFlight && rel >= 0 && rel <= buffered) {
    el.currentTime = rel
  } else {
    // A seek is the viewer asking for somewhere else, so it also earns a fresh
    // retry budget — a spent count from an earlier position should not make the
    // next seek fail on its first error.
    resetRecovery(t)
    // A paused element may not tick, and the next skip counts from here.
    position.value = t
    await startTranscodeAt(el, t)
  }
}

// selectSubtitle switches the active track (null = off). Selection persists
// across transcode restarts via reapplySubtitle, and (when persist) is saved as
// this device's preference so it auto-applies on the next title.
//
// An image track (ARGY-59) is the exception: there is no WebVTT to load, the
// subtitle is drawn by the encoder, so switching one on or off restarts the
// session from the current position. Playback jumps back a moment while ffmpeg
// warms up — unavoidable, since the frames themselves have to be re-made.
async function selectSubtitle(trackId: string | null, persist = true): Promise<void> {
  subMenuOpen.value = false
  const wasBurnIn = burnInTrack.value
  const wantsBurnIn = isBurnIn(trackId) ? trackId : null
  activeSubtitle.value = trackId
  removeSubtitleEl()
  if (wantsBurnIn !== wasBurnIn) {
    await switchBurnIn(wantsBurnIn)
  } else if (trackId && !wantsBurnIn) {
    await applySubtitle(trackId)
  }
  if (persist) void savePreferredSubtitle(trackId)
}

// switchBurnIn re-encodes the stream with (or without) an image subtitle drawn
// into it, resuming where the viewer was. The server keys sessions on the burned
// track, so this starts a new one rather than joining the running session.
async function switchBurnIn(trackId: string | null): Promise<void> {
  const el = video.value
  if (!el) return
  const resumeAt = position.value
  burnInTrack.value = trackId
  // A direct-play file has to become a transcode to carry a burned-in subtitle,
  // and go back to direct play when it's turned off.
  mode = trackId ? 'transcode' : nativeMode
  burnInSwitching.value = true
  try {
    if (mode === 'direct') {
      // Back to the original file: drop the HLS session and seek natively. Any
      // restart still in flight is superseded.
      gate.cancel()
      if (hls) {
        hls.destroy()
        hls = null
        sawFragment = false
      }
      if (transcodeSessionId) {
        const stopping = transcodeSessionId
        transcodeSessionId = ''
        await stopTranscode(stopping).catch(() => {})
      }
      baseOffset.value = 0
      // hls.attachMedia replaced the element's src with its own blob, so the
      // file has to be re-attached even though it was attached once already.
      directAttached = false
      attachDirect(el)
      el.currentTime = resumeAt
      if (pauseIntent.shouldPlay) void el.play().catch(() => {})
      // The transcode path reapplies the active caption at the end of
      // startTranscodeAt; this branch has to do it too, or switching straight
      // from a burned-in track to a text one leaves the row ticked with the cue
      // element already torn down and nothing fetching the new VTT.
      reapplySubtitle()
      return
    }
    resetRecovery(resumeAt)
    await startTranscodeAt(el, resumeAt)
  } finally {
    burnInSwitching.value = false
  }
}

// savePreferredSubtitle persists the subtitle choice for this device. Turning
// subtitles off keeps the last language, so re-enabling remembers it.
// buildPrefs assembles a full DevicePreferences from current state, so saving one
// facet (subtitle choice or caption style) never clobbers the others.
function buildPrefs(over: Partial<DevicePreferences>): DevicePreferences {
  return {
    subtitleEnabled: prefs.value?.subtitleEnabled ?? false,
    subtitleLanguage: prefs.value?.subtitleLanguage ?? null,
    audioLanguage: prefs.value?.audioLanguage ?? null,
    captionScale: captionScale.value,
    captionColor: captionColor.value,
    captionBackground: captionBackground.value,
    captionPosition: captionPosition.value,
    seriesAutoAdvance: prefs.value?.seriesAutoAdvance ?? true,
    ...over,
  }
}

function savePreferredSubtitle(trackId: string | null): Promise<void> {
  const track = trackId ? subtitleTracks.value.find((t) => t.id === trackId) : null
  const next = buildPrefs({
    subtitleEnabled: trackId != null,
    subtitleLanguage: track?.language ?? prefs.value?.subtitleLanguage ?? null,
  })
  prefs.value = next
  return putPreferences(next).catch(() => {})
}

function saveCaptionStyle(): void {
  const next = buildPrefs({})
  prefs.value = next
  void putPreferences(next).catch(() => {})
}
function setCaptionScale(v: number): void {
  captionScale.value = v
  saveCaptionStyle()
}
function setCaptionColor(v: string): void {
  captionColor.value = v
  saveCaptionStyle()
}
function setCaptionBackground(v: CaptionBg): void {
  captionBackground.value = v
  saveCaptionStyle()
}
function setCaptionPosition(v: CaptionPos): void {
  captionPosition.value = v
  // Re-place the cues already on the track so the move is live, no re-fetch.
  for (const c of subCues) c.line = cueLine.value
  saveCaptionStyle()
}

// applyPreferredSubtitle auto-enables the saved subtitle language once tracks
// load — only if the viewer hasn't already picked one this session.
function applyPreferredSubtitle(): void {
  if (activeSubtitle.value) return
  const p = prefs.value
  if (!p?.subtitleEnabled || !p.subtitleLanguage) return
  // Burn-in is never automatic: it costs a re-encode and can't be switched off
  // without another one, so it only ever happens because the viewer asked for it
  // in this session (ARGY-59). A saved "English subtitles on" must not silently
  // turn a passthrough 4K stream into a transcode on the next title.
  const match = subtitleTracks.value.find((t) => t.language === p.subtitleLanguage && !t.burnIn)
  if (match) void selectSubtitle(match.id, false)
}

// langLabel turns an ISO code into a display name ("ja" → "Japanese"), since the
// HLS renditions' NAME is ffmpeg's generic "audio_N". Falls back to the code.
function langLabel(code: string): string {
  if (!code || code === 'und') return ''
  try {
    return new Intl.DisplayNames(['en'], { type: 'language' }).of(code) ?? code.toUpperCase()
  } catch {
    return code.toUpperCase()
  }
}

// refreshAudioTracks rebuilds the picker list from hls.js's parsed renditions,
// de-duplicating labels when several tracks share a language (e.g. two English
// dubs), then reasserts the preferred language and syncs the active marker.
function refreshAudioTracks(): void {
  if (!hls) return
  const seen: Record<string, number> = {}
  audioTracks.value = hls.audioTracks.map((t) => {
    const lang = t.lang ?? ''
    let label = langLabel(lang) || t.name || `Track ${t.id + 1}`
    seen[label] = (seen[label] ?? 0) + 1
    if (seen[label] > 1) label = `${label} ${seen[label]}`
    return { id: t.id, label, lang }
  })
  applyPreferredAudio()
  activeAudioTrack.value = hls.audioTrack
}

// applyPreferredAudio selects the settled-on language once tracks load — the
// viewer's session pick or the saved device pref — and is reapplied after a
// transcode restart recreates the hls instance so the choice survives seeks.
function applyPreferredAudio(): void {
  const want = preferredAudioLang.value
  if (!want || !hls) return
  const match = audioTracks.value.find((t) => t.lang === want)
  if (match && hls.audioTrack !== match.id) hls.audioTrack = match.id
}

// selectAudio switches the active rendition and remembers the language as this
// device's preference so it auto-applies on the next title.
function selectAudio(id: number): void {
  audioMenuOpen.value = false
  if (!hls) return
  hls.audioTrack = id
  activeAudioTrack.value = id
  const t = audioTracks.value.find((a) => a.id === id)
  if (t) {
    preferredAudioLang.value = t.lang
    void savePreferredAudio(t.lang)
  }
}

function savePreferredAudio(lang: string): Promise<void> {
  const next = buildPrefs({ audioLanguage: lang })
  prefs.value = next
  return putPreferences(next).catch(() => {})
}

// The active audio language as a compact button label ("EN"/"JA"), mirroring the
// "CC" subtitle glyph so the current dub/sub is visible at a glance.
const activeAudioLabelShort = computed(() => {
  const t = audioTracks.value.find((a) => a.id === activeAudioTrack.value)
  return (t?.lang || 'aud').slice(0, 2).toUpperCase()
})

// applySubtitle fetches the WebVTT (authenticated), rewrites its cue timings for
// the current transcode offset, and loads the cues into the TextTrack. Rebuilding
// per offset keeps cues aligned whether we direct-play or seek a transcode.
async function applySubtitle(trackId: string): Promise<void> {
  const el = video.value
  const track = subtitleTracks.value.find((t) => t.id === trackId)
  if (!el || !track) return
  // An image track is already in the picture; there is no WebVTT to fetch, and
  // asking for one is a 502 from an endpoint that refuses it by design.
  if (track.burnIn) return
  try {
    const token = getToken()
    const r = await fetch(subtitleUrl(itemId, trackId), {
      headers: {
        [CLIENT_HEADER]: CLIENT_ID,
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
      },
    })
    if (!r.ok) return
    let text = await r.text()
    if (baseOffset.value > 0) text = shiftVtt(text, -baseOffset.value)
    // A stale selection may have changed while we awaited the fetch.
    if (activeSubtitle.value !== trackId) return
    const cues = parseVttCues(text)
    clearSubCues()
    if (!subTrack) subTrack = el.addTextTrack('subtitles', 'Argosy', track.language || 'und')
    for (const c of cues) {
      const cue = new VTTCue(c.start, c.end, c.text)
      // Place cues per the viewer's position preset (default "raised", 84% from
      // the top) so they sit above the control bar; the browser default pins them
      // to the very bottom, behind the controls.
      cue.snapToLines = false
      cue.line = cueLine.value
      subTrack.addCue(cue)
      subCues.push(cue)
    }
    subTrack.mode = 'showing'
  } catch {
    /* leave subtitles off on failure */
  }
}

// reapplySubtitle rebuilds the active track against a new transcode offset.
function reapplySubtitle(): void {
  if (activeSubtitle.value) void applySubtitle(activeSubtitle.value)
}

function clearSubCues(): void {
  if (subTrack) {
    for (const c of subCues) {
      try {
        subTrack.removeCue(c)
      } catch {
        /* cue already gone */
      }
    }
  }
  subCues = []
}

function removeSubtitleEl(): void {
  clearSubCues()
  if (subTrack) subTrack.mode = 'disabled'
}

// fullscreen toggles: exit when already fullscreen, otherwise expand the stable
// root in App.vue (ARGY-287) so fullscreen survives the keyed remount on auto-advance.
function fullscreen(): void {
  if (document.fullscreenElement) {
    void document.exitFullscreen().catch(() => {})
    return
  }
  const el = fullscreenTarget<HTMLElement>(video.value)
  if (el?.requestFullscreen) void el.requestFullscreen().catch(() => {})
}

function onFullscreenChange(): void {
  isFullscreen.value = !!document.fullscreenElement
}
onMounted(() => document.addEventListener('fullscreenchange', onFullscreenChange))
onBeforeUnmount(() => document.removeEventListener('fullscreenchange', onFullscreenChange))

function resume(): void {
  resumeOpen.value = false
  void playFrom(resumeFrom.value)
}

function startOver(): void {
  resumeOpen.value = false
  void playFrom(0)
}

function goBack(): void {
  // Go to the title's detail page deterministically. A plain router.back() can land
  // on a previously-played episode, because auto-advance navigates between
  // episodes (ARGY-108). Films route by their own id; episodes by their series
  // (nextEpisode shares the current series).
  const it = item.value
  const target =
    it?.kind === 'movie'
      ? { name: 'movie', params: { id: itemId } }
      : nextEpisode.value?.seriesId
        ? { name: 'series', params: { id: nextEpisode.value.seriesId } }
        : null

  if (!target) {
    // Last episode (no next) or unknown context: fall back to the entry point.
    // advance() uses router.replace, so this won't resurface an earlier episode.
    // history.state.back (not history.length) is the "came from in-app" signal —
    // a deep-linked player has no in-app history and should land on Home.
    if (window.history.state?.back != null) router.back()
    else void router.push({ name: 'home' })
    return
  }

  // If we arrived straight from this detail page (series → episode), step back
  // onto that existing history entry rather than stacking a second copy — so a
  // further "back" from the detail page unwinds to where we started (library/home).
  // Otherwise (resumed straight from Home/Continue-Watching, or rolled in via
  // auto-advance) the player entry has no detail page under it, so *replace* it
  // with the detail page instead of pushing. Pushing would leave the player
  // sitting beneath the detail page, and the detail page's own back button would
  // walk right back into playback (ARGY-108). Vue Router records the previous
  // location in history.state.back, which lets us tell the two cases apart.
  const targetPath = router.resolve(target).fullPath
  if (window.history.state?.back === targetPath) {
    router.back()
  } else {
    void router.replace(target)
  }
}

function onKey(e: KeyboardEvent): void {
  if (resumeOpen.value) return
  if (e.key === 'Escape' && subMenuOpen.value) {
    subMenuOpen.value = false
    return
  }
  if (e.key === 'Escape' && upNextOpen.value) {
    cancelUpNext()
    return
  }
  // 'n' jumps to the next episode while the card is up (ARGY-90).
  if (e.key === 'n' && upNextOpen.value && nextEpisode.value) {
    playNext()
    return
  }
  if (e.key === ' ') {
    e.preventDefault()
    togglePlay()
  } else if (e.key === 'ArrowLeft') skip(-10)
  else if (e.key === 'ArrowRight') skip(10)
  else if (e.key === 'f') fullscreen()
  else if (e.key === 'c' && subtitleTracks.value.length) subMenuOpen.value = !subMenuOpen.value
  else if (e.key === 'a' && audioTracks.value.length > 1) audioMenuOpen.value = !audioMenuOpen.value
  else if (e.key === 'Escape') goBack()
}
onMounted(() => window.addEventListener('keydown', onKey))
onBeforeUnmount(() => window.removeEventListener('keydown', onKey))
</script>

<template>
  <!-- Per-device caption styling, applied to the native ::cue pseudo-element. -->
  <component :is="'style'">{{ cueCss }}</component>
  <div class="player" :class="{ idle: !controlsVisible }" @mousemove="poke">
    <div class="backdrop" :style="backdrop" />
    <div class="arg-hatch backdrop-hatch" />
    <video ref="video" class="video" playsinline @click="togglePlay" />
    <div class="vignette" />

    <!-- top chrome -->
    <div class="top" :class="{ hidden: !controlsVisible }">
      <div class="top-left">
        <button class="back" type="button" @click="goBack">‹</button>
        <div>
          <div class="title">{{ headerTitle }}</div>
          <div class="sub">{{ item?.year ?? '' }}</div>
        </div>
      </div>
      <div class="top-right">
        <span v-if="quality" class="quality">{{ quality }}</span>
        <button
          class="icon-btn"
          type="button"
          :title="isFullscreen ? 'Exit fullscreen' : 'Fullscreen'"
          @click="fullscreen"
        >
          {{ isFullscreen ? '▢' : '⛶' }}
        </button>
      </div>
    </div>

    <!-- preparing transcode -->
    <div v-if="starting" class="center prep">
      <div class="prep-card">
        <div class="prep-spinner" />
        <div class="prep-text">Preparing your stream…</div>
        <div class="prep-sub">Transcoding for your device</div>
      </div>
    </div>

    <!-- center play -->
    <div v-if="!playing && !error && !starting && !resumeOpen" class="center">
      <button class="big-play" type="button" @click="togglePlay">▶</button>
    </div>

    <!-- error overlay -->
    <div v-if="error" class="error">
      <div class="error-card">
        <div class="error-eyebrow">Playback interrupted</div>
        <p>{{ error }}</p>
        <button type="button" @click="goBack">Back to details</button>
      </div>
    </div>

    <!-- bottom controls -->
    <div class="bottom" :class="{ hidden: !controlsVisible }">
      <div class="scrub">
        <span class="t">{{ formatClock(displayTime) }}</span>
        <div
          ref="bar"
          class="bar"
          :class="{ scrubbing: dragging }"
          role="slider"
          tabindex="0"
          aria-label="Seek"
          :aria-valuemin="0"
          :aria-valuemax="Math.round(duration)"
          :aria-valuenow="Math.round(displayTime)"
          :aria-valuetext="formatClock(displayTime)"
          @pointerdown="onScrubDown"
          @pointermove="onScrubMove"
          @pointerup="onScrubUp"
          @pointercancel="onScrubUp"
          @keydown="onBarKey"
        >
          <div class="fill" :style="{ width: `${displayPct}%` }" />
          <div class="knob" :style="{ left: `${displayPct}%` }" />
        </div>
        <span class="t">{{ duration ? `-${formatClock(duration - displayTime)}` : '—' }}</span>
      </div>
      <div class="buttons">
        <div class="btn-left">
          <div class="device-pill">
            <span class="dot" /> Playing on {{ session.deviceName || 'this device' }}
          </div>
        </div>
        <div class="btn-mid">
          <button class="ctrl" type="button" title="Back 10s" @click="skip(-10)">
            <span class="ic">↺</span><span class="lbl">10s</span>
          </button>
          <button
            class="ctrl primary"
            :class="{ glow: !playing }"
            type="button"
            :title="playing ? 'Pause' : 'Play'"
            @click="togglePlay"
          >
            <span class="ic">{{ playing ? '❚❚' : '▶' }}</span>
            <span class="lbl">{{ playing ? 'Pause' : 'Play' }}</span>
          </button>
          <button class="ctrl" type="button" title="Forward 10s" @click="skip(10)">
            <span class="ic">↻</span><span class="lbl">10s</span>
          </button>
        </div>
        <div class="btn-right">
          <div v-if="audioTracks.length > 1" class="cc-wrap">
            <button
              class="ctrl icon-only on"
              type="button"
              title="Audio track"
              @click="toggleAudioMenu"
            >
              <span class="ic cc">{{ activeAudioLabelShort }}</span>
            </button>
            <div v-if="audioMenuOpen" class="cc-menu">
              <div class="cc-head">Audio</div>
              <div class="cc-scroll">
                <button
                  v-for="t in visibleAudioTracks"
                  :key="t.id"
                  class="cc-item"
                  :class="{ sel: activeAudioTrack === t.id }"
                  type="button"
                  @click="selectAudio(t.id)"
                >
                  <span class="cc-label">{{ t.label }}</span>
                  <span v-if="activeAudioTrack === t.id" class="cc-check">✓</span>
                </button>
                <button
                  v-if="moreAudioTracks.length"
                  class="cc-item cc-more"
                  type="button"
                  @click="audioMoreOpen = !audioMoreOpen"
                >
                  <span class="cc-label">{{
                    audioMoreOpen ? 'Fewer options' : `More options (${moreAudioTracks.length})`
                  }}</span>
                  <span class="cc-chev">{{ audioMoreOpen ? '▴' : '▾' }}</span>
                </button>
              </div>
            </div>
          </div>
          <div v-if="subtitleTracks.length" class="cc-wrap">
            <button
              class="ctrl icon-only"
              :class="{ on: activeSubtitle }"
              type="button"
              title="Subtitles"
              @click="toggleSubMenu"
            >
              <span class="ic cc">CC</span>
            </button>
            <div v-if="subMenuOpen" class="cc-menu">
              <div class="cc-head">Subtitles</div>
              <button
                class="cc-item"
                :class="{ sel: !activeSubtitle }"
                type="button"
                :disabled="burnInSwitching"
                @click="selectSubtitle(null)"
              >
                <span class="cc-label">Off</span>
                <span v-if="!activeSubtitle" class="cc-check">✓</span>
              </button>
              <div class="cc-scroll">
                <button
                  v-for="t in visibleSubtitleTracks"
                  :key="t.id"
                  class="cc-item"
                  :class="{ sel: activeSubtitle === t.id }"
                  type="button"
                  :disabled="burnInSwitching"
                  :title="
                    t.burnIn
                      ? 'Picture-based subtitles. Turning these on re-encodes the stream, so playback restarts.'
                      : undefined
                  "
                  @click="selectSubtitle(t.id)"
                >
                  <span class="cc-label">
                    {{ t.label }}
                    <span v-if="t.burnIn" class="cc-src cc-burn">Burned in</span>
                    <span v-else class="cc-src">{{
                      t.source === 'opensubtitles' ? 'OpenSubtitles' : 'Embedded'
                    }}</span>
                  </span>
                  <span v-if="activeSubtitle === t.id" class="cc-check">✓</span>
                </button>
                <button
                  v-if="moreSubtitleTracks.length"
                  class="cc-item cc-more"
                  type="button"
                  @click="subMoreOpen = !subMoreOpen"
                >
                  <span class="cc-label">{{
                    subMoreOpen ? 'Fewer options' : `More options (${moreSubtitleTracks.length})`
                  }}</span>
                  <span class="cc-chev">{{ subMoreOpen ? '▴' : '▾' }}</span>
                </button>
              </div>
              <p v-if="burnInSwitching" class="cc-note">Restarting the stream…</p>
              <p v-else-if="hasBurnInTracks" class="cc-note">
                “Burned in” subtitles are pictures, not text — they’re painted into the video, so
                switching them on or off restarts playback.
              </p>

              <div class="cc-head cc-style-head">Caption style</div>
              <div class="cc-style-row">
                <span class="cc-style-label">Size</span>
                <div class="cc-seg">
                  <button
                    v-for="s in CAPTION_SCALES"
                    :key="s.v"
                    type="button"
                    :class="{ on: captionScale === s.v }"
                    @click="setCaptionScale(s.v)"
                  >
                    {{ s.label }}
                  </button>
                </div>
              </div>
              <div class="cc-style-row">
                <span class="cc-style-label">Color</span>
                <div class="cc-swatches">
                  <button
                    v-for="c in CAPTION_COLORS"
                    :key="c"
                    type="button"
                    class="cc-swatch"
                    :class="{ on: captionColor === c }"
                    :style="{ background: c }"
                    @click="setCaptionColor(c)"
                  />
                </div>
              </div>
              <div class="cc-style-row">
                <span class="cc-style-label">Background</span>
                <div class="cc-seg">
                  <button
                    type="button"
                    :class="{ on: captionBackground === 'translucent' }"
                    @click="setCaptionBackground('translucent')"
                  >
                    Dim
                  </button>
                  <button
                    type="button"
                    :class="{ on: captionBackground === 'solid' }"
                    @click="setCaptionBackground('solid')"
                  >
                    Solid
                  </button>
                  <button
                    type="button"
                    :class="{ on: captionBackground === 'none' }"
                    @click="setCaptionBackground('none')"
                  >
                    None
                  </button>
                </div>
              </div>
              <div class="cc-style-row">
                <span class="cc-style-label">Position</span>
                <div class="cc-seg">
                  <button
                    v-for="p in CAPTION_POSITIONS"
                    :key="p.v"
                    type="button"
                    :class="{ on: captionPosition === p.v }"
                    @click="setCaptionPosition(p.v)"
                  >
                    {{ p.label }}
                  </button>
                </div>
              </div>
            </div>
          </div>
        </div>
      </div>
    </div>

    <!-- Up Next / Play Next: auto-advance to the next episode (ARGY-89/90).
         Surfaces once the credits window begins; the countdown mirrors the time
         left until the automatic roll-over (which fires shortly before the file
         ends), and "Play Next" jumps straight into the next episode. -->
    <div v-if="upNextOpen && nextEpisode" class="up-next">
      <div class="up-next-card">
        <div class="up-next-head">
          <span class="up-next-eyebrow">Up Next</span>
          <span v-if="!upNextHeld" class="up-next-count">in {{ upNextCountdown }}s</span>
        </div>
        <div class="up-next-title">{{ nextEpisodeLabel }}</div>
        <div v-if="nextEpisode.seriesTitle" class="up-next-series">
          {{ nextEpisode.seriesTitle }}
        </div>
        <div class="up-next-actions">
          <button class="up-next-play" type="button" @click="playNext">⏭ Play Next</button>
          <button class="up-next-cancel" type="button" @click="cancelUpNext">Cancel</button>
        </div>
      </div>
    </div>

    <!-- ★ cross-device resume prompt -->
    <div v-if="resumeOpen" class="resume-scrim">
      <div class="resume-card">
        <div class="resume-eyebrow"><span>⇄</span> Cross-device resume</div>
        <div class="resume-title">Pick up where you left off?</div>
        <div class="resume-body">
          You were watching <strong>{{ item?.title }}</strong> on another device in your Fleet.
        </div>
        <div class="resume-stat">
          <div>
            <div class="stat-label">Left off at</div>
            <div class="stat-time">{{ formatClock(resumeFrom) }}</div>
          </div>
          <div class="stat-right">
            <span>{{ formatClock(remaining || duration - resumeFrom) }} remaining</span>
          </div>
        </div>
        <button class="resume-primary" type="button" @click="resume">
          Resume from {{ formatClock(resumeFrom) }}
        </button>
        <button class="resume-ghost" type="button" @click="startOver">
          Start from the beginning
        </button>
        <div class="resume-foot">Synced across your Fleet</div>
      </div>
    </div>
  </div>
</template>

<style scoped>
.player {
  position: relative;
  min-height: 100vh;
  background: var(--arg-ink);
  overflow: hidden;
}
.backdrop {
  position: absolute;
  inset: 0;
  opacity: 0.25;
}
.backdrop-hatch {
  position: absolute;
  inset: 0;
  opacity: 0.4;
}
.video {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  object-fit: contain;
  background: transparent;
}
.vignette {
  position: absolute;
  inset: 0;
  pointer-events: none;
  background: radial-gradient(
    80% 60% at 50% 42%,
    rgba(0, 0, 0, 0) 0%,
    rgba(8, 8, 7, 0.35) 75%,
    var(--arg-ink) 100%
  );
}
.top {
  position: absolute;
  top: 0;
  left: 0;
  right: 0;
  padding: 24px 30px;
  display: flex;
  align-items: center;
  justify-content: space-between;
  background: linear-gradient(#0c0c0bcc, transparent);
  transition: opacity 0.3s ease;
}
.top.hidden,
.bottom.hidden {
  opacity: 0;
  pointer-events: none;
}
.player.idle {
  cursor: none;
}
.top-left {
  display: flex;
  align-items: center;
  gap: 16px;
}
.back {
  width: 40px;
  height: 40px;
  border-radius: var(--arg-r);
  border: 1px solid var(--arg-line-2);
  background: rgba(20, 20, 19, 0.6);
  color: var(--arg-cream);
  font: 700 18px var(--arg-display);
  cursor: pointer;
}
.back:hover {
  border-color: var(--arg-accent);
}
.title {
  font: 700 17px var(--arg-display);
}
.sub {
  font: 500 12px var(--arg-body);
  color: var(--arg-dim);
}
.top-right {
  display: flex;
  align-items: center;
  gap: 10px;
}
.quality {
  height: 32px;
  display: inline-flex;
  align-items: center;
  padding: 0 12px;
  border-radius: 8px;
  border: 1px solid rgba(201, 154, 78, 0.5);
  background: var(--arg-accent-bg-2);
  color: var(--arg-accent);
  font: 800 12px var(--arg-display);
  letter-spacing: 0.04em;
}
.icon-btn {
  width: 38px;
  height: 32px;
  border-radius: 8px;
  border: 1px solid var(--arg-line-2);
  background: rgba(20, 20, 19, 0.5);
  color: var(--arg-cream);
  font-size: 16px;
  line-height: 1;
  cursor: pointer;
}
.icon-btn:hover {
  border-color: var(--arg-accent);
  color: #fff;
}
/* Lives in the left zone of the controls row (far left, under the progress bar)
   — the mirror of the CC control in the right zone. */
.device-pill {
  display: inline-flex;
  align-items: center;
  gap: 8px;
  padding: 8px 13px;
  border-radius: 999px;
  border: 1px solid var(--arg-line-2);
  background: rgba(20, 20, 19, 0.5);
  font: 600 12px var(--arg-body);
  color: var(--arg-dim);
}
.dot {
  width: 7px;
  height: 7px;
  border-radius: 50%;
  background: var(--arg-accent);
  box-shadow: 0 0 8px var(--arg-accent);
}
.center {
  position: absolute;
  inset: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  pointer-events: none;
}
.big-play {
  pointer-events: auto;
  width: 84px;
  height: 84px;
  border-radius: 50%;
  border: 1px solid var(--arg-line-3);
  background: rgba(20, 20, 19, 0.45);
  backdrop-filter: blur(4px);
  color: var(--arg-cream);
  font: 400 28px var(--arg-display);
  cursor: pointer;
}
.big-play:hover {
  background: rgba(201, 154, 78, 0.22);
  border-color: var(--arg-accent);
}
.prep {
  pointer-events: none;
}
.prep-card {
  text-align: center;
}
.prep-spinner {
  width: 46px;
  height: 46px;
  margin: 0 auto 18px;
  border-radius: 50%;
  border: 3px solid rgba(201, 154, 78, 0.25);
  border-top-color: var(--arg-accent);
  animation: argSpin 0.9s linear infinite;
}
.prep-text {
  font: 700 16px var(--arg-display);
}
.prep-sub {
  margin-top: 5px;
  font: 500 12.5px var(--arg-body);
  color: var(--arg-dim);
}
@keyframes argSpin {
  to {
    transform: rotate(360deg);
  }
}
.error {
  position: absolute;
  inset: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  padding: 30px;
}
.error-card {
  max-width: 420px;
  text-align: center;
  padding: 32px;
  border-radius: var(--arg-r-xl);
  background: linear-gradient(160deg, #201d18, #161513);
  border: 1px solid var(--arg-line-2);
}
.error-eyebrow {
  font: 700 11px var(--arg-display);
  letter-spacing: 0.2em;
  text-transform: uppercase;
  color: var(--arg-accent);
}
.error-card p {
  margin: 14px 0 22px;
  font: 400 14px/1.6 var(--arg-body);
  color: var(--arg-soft);
}
.error-card button {
  padding: 12px 22px;
  border: 1px solid var(--arg-line-2);
  border-radius: var(--arg-r);
  background: transparent;
  color: var(--arg-cream);
  font: 600 14px var(--arg-body);
  cursor: pointer;
}
.error-card button:hover {
  border-color: var(--arg-accent);
}
.bottom {
  position: absolute;
  left: 0;
  right: 0;
  bottom: 0;
  padding: 30px 40px;
  background: linear-gradient(transparent, var(--arg-ink) 70%);
  transition: opacity 0.3s ease;
}
.scrub {
  display: flex;
  align-items: center;
  gap: 14px;
  font: 600 12px var(--arg-body);
  color: var(--arg-soft-2);
}
.t {
  font-variant-numeric: tabular-nums;
}
.bar {
  position: relative;
  flex: 1;
  height: 5px;
  border-radius: 3px;
  background: rgba(234, 234, 229, 0.16);
  cursor: pointer;
  /* Let a touch drag scrub instead of scrolling the page. */
  touch-action: none;
  transition: height 0.12s ease;
}
/* Forgiving hit target (ARGY-105): a transparent overlay taller than the 5px
   visual fill, so clicks/drags near the bar still register — the look is
   unchanged, only the pointer catchment grows. */
.bar::before {
  content: '';
  position: absolute;
  left: 0;
  right: 0;
  top: 50%;
  height: 20px;
  transform: translateY(-50%);
}
/* Hover/drag affordance: the bar thickens and the knob grows so the target
   visibly enlarges while you aim at or scrub it. */
.bar:hover,
.bar.scrubbing {
  height: 7px;
}
.bar:focus-visible {
  outline: 2px solid var(--arg-accent);
  outline-offset: 5px;
}
.fill {
  position: absolute;
  left: 0;
  top: 0;
  bottom: 0;
  border-radius: 3px;
  background: var(--arg-accent);
}
.knob {
  position: absolute;
  top: 50%;
  width: 14px;
  height: 14px;
  border-radius: 50%;
  background: var(--arg-cream);
  transform: translate(-50%, -50%);
  box-shadow: 0 0 0 4px rgba(201, 154, 78, 0.3);
  transition:
    width 0.12s ease,
    height 0.12s ease;
}
.bar:hover .knob,
.bar.scrubbing .knob {
  width: 18px;
  height: 18px;
}
.buttons {
  position: relative;
  margin-top: 20px;
  display: flex;
  align-items: center;
  gap: 18px;
}
/* Three zones: device pill (far left), transport controls (centered by the
   equal-flex sides), CC (far right). */
.btn-left,
.btn-right {
  flex: 1;
  display: flex;
  align-items: center;
}
.btn-right {
  justify-content: flex-end;
}
.btn-mid {
  display: flex;
  align-items: center;
  gap: 18px;
}
.ctrl {
  display: inline-flex;
  align-items: center;
  gap: 9px;
  padding: 11px 20px;
  border-radius: 999px;
  border: 1px solid var(--arg-line-2);
  background: rgba(20, 20, 19, 0.55);
  color: var(--arg-cream);
  cursor: pointer;
  font: 600 14px var(--arg-body);
}
.ctrl:hover {
  border-color: var(--arg-accent);
  color: #fff;
}
.ctrl .ic {
  font-size: 19px;
  line-height: 1;
  color: var(--arg-accent);
}
.ctrl .lbl {
  font: 600 14px var(--arg-body);
}
.ctrl.primary {
  /* Fixed width so swapping Play ⇄ Pause never resizes the button. */
  min-width: 138px;
  justify-content: center;
  padding: 13px 30px;
  background: var(--arg-accent);
  border-color: var(--arg-accent);
  color: var(--arg-bg);
}
/* CC drops the outer transport pill — just the "CC" badge, no surrounding
   border/background. */
.ctrl.icon-only {
  padding: 8px;
  gap: 0;
  border-color: transparent;
  background: transparent;
}
.ctrl.icon-only:hover {
  border-color: transparent;
  background: rgba(234, 234, 229, 0.06);
}
/* Paused → the play button breathes a brass glow, echoing the resume card. */
.ctrl.primary.glow {
  animation: playGlow 2.6s ease-in-out infinite;
}
@keyframes playGlow {
  0%,
  100% {
    box-shadow: 0 0 16px 1px rgba(201, 154, 78, 0.45);
  }
  50% {
    box-shadow: 0 0 30px 5px rgba(201, 154, 78, 0.72);
  }
}
.ctrl.primary .ic {
  color: var(--arg-bg);
  font-size: 17px;
}
.ctrl.primary:hover {
  background: var(--arg-accent-hi);
  color: var(--arg-bg);
}
/* Active CC keeps the same (borderless) outer as inactive — the inner badge
   fill is signal enough; no gold outline. */
.ctrl.on {
  border-color: transparent;
}
.ctrl.on .ic.cc {
  border-color: var(--arg-accent);
  background: var(--arg-accent);
  color: var(--arg-bg);
}
.ic.cc {
  font: 800 11px var(--arg-display);
  letter-spacing: 0.04em;
  padding: 2px 5px;
  border-radius: 4px;
  border: 1.5px solid var(--arg-accent);
  color: var(--arg-accent);
}
.cc-wrap {
  position: relative;
}
.cc-menu {
  position: absolute;
  bottom: calc(100% + 12px);
  right: 0;
  min-width: 248px;
  /* Track-heavy files (20+ subtitle streams) must not push the menu past the
     top of the viewport — cap it and let the track list scroll instead. */
  max-height: min(60vh, 540px);
  display: flex;
  flex-direction: column;
  padding: 7px;
  border-radius: var(--arg-r-lg);
  /* Translucent so the media stays visible behind the picker. */
  background: rgba(18, 17, 15, 0.78);
  backdrop-filter: blur(16px) saturate(1.1);
  border: 1px solid var(--arg-line-2);
  box-shadow: 0 18px 44px rgba(0, 0, 0, 0.5);
  animation: argFade 0.16s ease;
}
/* Everything except the track list ("Off", headers, caption style) stays
   pinned; only the tracks scroll. */
.cc-menu > * {
  flex: 0 0 auto;
}
.cc-menu > .cc-scroll {
  flex: 0 1 auto;
  min-height: 0;
  overflow-y: auto;
  overscroll-behavior: contain;
}
.cc-head {
  padding: 6px 10px 8px;
  font: 700 10px var(--arg-display);
  letter-spacing: 0.18em;
  text-transform: uppercase;
  color: var(--arg-dim);
}
.cc-style-head {
  margin-top: 6px;
  border-top: 1px solid var(--arg-line-2);
  padding-top: 12px;
}
.cc-style-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  padding: 6px 10px;
}
.cc-style-label {
  font: 500 12.5px var(--arg-body);
  color: var(--arg-soft);
}
.cc-seg {
  display: flex;
  gap: 4px;
}
.cc-seg button {
  min-width: 34px;
  padding: 5px 9px;
  border-radius: var(--arg-r-sm);
  border: 1px solid var(--arg-line-2);
  background: transparent;
  color: var(--arg-soft);
  font: 600 11.5px var(--arg-body);
  cursor: pointer;
}
.cc-seg button.on {
  background: var(--arg-accent);
  border-color: var(--arg-accent);
  color: var(--arg-bg);
}
.cc-swatches {
  display: flex;
  gap: 7px;
}
.cc-swatch {
  width: 22px;
  height: 22px;
  border-radius: 50%;
  border: 2px solid transparent;
  cursor: pointer;
}
.cc-swatch.on {
  border-color: var(--arg-accent);
  box-shadow: 0 0 0 2px rgba(0, 0, 0, 0.5) inset;
}
.cc-item {
  width: 100%;
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 12px;
  padding: 10px 11px;
  border: none;
  border-radius: var(--arg-r);
  background: transparent;
  color: var(--arg-cream);
  font: 600 13.5px var(--arg-body);
  text-align: left;
  cursor: pointer;
}
.cc-item:hover {
  background: rgba(201, 154, 78, 0.12);
}
.cc-item.sel {
  background: var(--arg-accent-bg);
}
/* The preferred-language fold's expander row (ARGY-154): quieter than a real
   track so it reads as a control, not a selectable option. */
.cc-item.cc-more {
  color: var(--arg-dim);
  font-size: 12.5px;
}
.cc-chev {
  color: var(--arg-dim);
  font-size: 11px;
}
.cc-label {
  display: flex;
  flex-direction: column;
  gap: 2px;
}
.cc-src {
  font: 500 10.5px var(--arg-body);
  color: var(--arg-dim);
}
/* An image subtitle costs a re-encode, so its row says what it is rather than
   where it came from — the choice is different in kind, not in source (ARGY-59). */
.cc-src.cc-burn {
  color: var(--arg-accent);
}
.cc-item:disabled {
  opacity: 0.5;
  cursor: default;
}
/* The one line of explanation under the track list, for a choice whose cost
   isn't obvious from its label. */
.cc-note {
  margin: 6px 11px 2px;
  font: 500 11px var(--arg-body);
  color: var(--arg-dim);
  line-height: 1.4;
}
.cc-check {
  color: var(--arg-accent);
  font-size: 13px;
}
/* Up Next card: a compact, non-modal overlay in the bottom-right so the tail of
   the episode stays visible behind it. Sits above the controls' fade zone. */
.up-next {
  position: absolute;
  right: 30px;
  bottom: 130px;
  z-index: 4;
  animation: argFade 0.25s ease;
}
.up-next-card {
  width: 320px;
  padding: 18px 20px;
  border-radius: var(--arg-r-lg);
  background: rgba(18, 17, 15, 0.86);
  backdrop-filter: blur(16px) saturate(1.1);
  border: 1px solid rgba(201, 154, 78, 0.32);
  box-shadow: 0 18px 44px rgba(0, 0, 0, 0.5);
}
.up-next-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
}
.up-next-eyebrow {
  font: 700 11px var(--arg-display);
  letter-spacing: 0.2em;
  text-transform: uppercase;
  color: var(--arg-accent);
}
.up-next-count {
  font: 600 12px var(--arg-body);
  color: var(--arg-dim);
  font-variant-numeric: tabular-nums;
}
.up-next-title {
  margin-top: 12px;
  font: 700 17px/1.3 var(--arg-display);
  color: var(--arg-cream);
}
.up-next-series {
  margin-top: 4px;
  font: 500 12.5px var(--arg-body);
  color: var(--arg-dim);
}
.up-next-actions {
  margin-top: 16px;
  display: flex;
  gap: 10px;
}
.up-next-play {
  flex: 1;
  padding: 11px;
  border: none;
  border-radius: var(--arg-r);
  background: var(--arg-accent);
  color: var(--arg-bg);
  font: 700 14px var(--arg-display);
  cursor: pointer;
}
.up-next-play:hover {
  background: var(--arg-accent-hi);
}
.up-next-cancel {
  padding: 11px 18px;
  border: 1px solid var(--arg-line-2);
  border-radius: var(--arg-r);
  background: transparent;
  color: var(--arg-soft-2);
  font: 600 13px var(--arg-body);
  cursor: pointer;
}
.up-next-cancel:hover {
  border-color: var(--arg-cream);
}
.resume-scrim {
  position: absolute;
  inset: 0;
  background: rgba(8, 8, 7, 0.72);
  backdrop-filter: blur(6px);
  display: flex;
  align-items: center;
  justify-content: center;
  padding: 30px;
  animation: argFade 0.35s ease;
}
.resume-card {
  position: relative;
  width: 100%;
  max-width: 440px;
  padding: 38px 36px 32px;
  border-radius: var(--arg-r-xl);
  background: linear-gradient(160deg, #201d18, #161513);
  border: 1px solid rgba(201, 154, 78, 0.32);
  animation: argPulse 3.4s ease-in-out infinite;
}
.resume-eyebrow {
  display: flex;
  align-items: center;
  gap: 9px;
  font: 700 11px var(--arg-display);
  letter-spacing: 0.2em;
  text-transform: uppercase;
  color: var(--arg-accent);
}
.resume-title {
  margin-top: 18px;
  font: 700 21px/1.25 var(--arg-display);
}
.resume-body {
  margin-top: 8px;
  font: 400 14px/1.55 var(--arg-body);
  color: #a8a89f;
}
.resume-stat {
  margin-top: 22px;
  display: flex;
  align-items: flex-end;
  justify-content: space-between;
  padding: 18px 20px;
  border-radius: var(--arg-r-lg);
  background: var(--arg-accent-bg);
  border: 1px solid rgba(201, 154, 78, 0.18);
}
.stat-label {
  font: 500 11px var(--arg-display);
  letter-spacing: 0.14em;
  text-transform: uppercase;
  color: #8a8a82;
}
.stat-time {
  margin-top: 4px;
  font: 800 34px var(--arg-display);
  letter-spacing: -0.01em;
  font-variant-numeric: tabular-nums;
}
.stat-right {
  text-align: right;
  font: 500 12px var(--arg-body);
  color: #8a8a82;
}
.stat-right span {
  color: var(--arg-accent);
}
.resume-primary {
  margin-top: 22px;
  width: 100%;
  padding: 15px;
  border: none;
  border-radius: var(--arg-r);
  background: var(--arg-accent);
  color: var(--arg-bg);
  font: 700 15px var(--arg-display);
  cursor: pointer;
}
.resume-primary:hover {
  background: var(--arg-accent-hi);
}
.resume-ghost {
  margin-top: 10px;
  width: 100%;
  padding: 13px;
  border: 1px solid var(--arg-line-2);
  border-radius: var(--arg-r);
  background: transparent;
  color: var(--arg-soft-2);
  font: 600 14px var(--arg-body);
  cursor: pointer;
}
.resume-ghost:hover {
  border-color: var(--arg-cream);
}
.resume-foot {
  margin-top: 18px;
  text-align: center;
  font: 500 11px var(--arg-body);
  color: var(--arg-faint-2);
}
</style>

<!-- ::cue lives on the native text-track overlay, which scoped styles can't
     reach — keep this block unscoped (manually namespaced to .player). -->
<style>
.player video::cue {
  font-size: 2.9vh; /* ~30% smaller than the browser default */
  line-height: 1.32;
  background: rgba(8, 8, 7, 0.62);
}
</style>
