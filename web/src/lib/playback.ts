import { api, ApiError, getToken } from '@/api/client'
import type { components } from '@/api/schema'

export type PlayState = components['schemas']['PlayState']
export type ContinueItem = components['schemas']['ContinueItem']
export type OnDeckItem = components['schemas']['OnDeckItem']
export type PlaybackInfo = components['schemas']['PlaybackInfo']
export type TranscodeSession = components['schemas']['TranscodeSession']
export type SubtitleTrack = components['schemas']['SubtitleTrack']
export type DevicePreferences = components['schemas']['DevicePreferences']
export type UserPreferences = components['schemas']['UserPreferences']

// getUserPreferences returns the profile's account-wide preferences (e.g. the
// home layout), defaulting to discovery on the server when unset.
export async function getUserPreferences(): Promise<UserPreferences | null> {
  const { data } = await api.GET('/api/v1/user/preferences')
  return data ?? null
}

export async function putUserPreferences(prefs: UserPreferences): Promise<void> {
  await api.PUT('/api/v1/user/preferences', { body: prefs })
}

// getPreferences returns this device's saved playback preferences (subtitle
// language/on-off, audio language). Defaults (subtitles off) when none saved.
export async function getPreferences(): Promise<DevicePreferences | null> {
  const { data } = await api.GET('/api/v1/preferences')
  return data ?? null
}

// putPreferences persists this device's playback preferences.
export async function putPreferences(prefs: DevicePreferences): Promise<void> {
  await api.PUT('/api/v1/preferences', { body: prefs })
}

// supportsHevc reports whether this client can play 4K HEVC (including 10-bit
// Main 10 / HDR) in fMP4 via MSE. We probe the hardest case — Main 10 at level
// 5.1 (4K) — so a positive answer means it's safe for the server to copy *any*
// HEVC source untouched (native resolution, bit depth, HDR) instead of
// re-encoding it down to H.264 1080p. hvc1 matches the sample-entry tag we mux.
//
// The string must stay the same *shape* as the one the server advertises in a
// master playlist (`hvc1.<profile>.4.L<level>.B0`), because that is the string
// hls.js re-checks with isTypeSupported before it will touch the variant —
// answering "yes, HEVC" here about a form the browser then rejects is what made
// ARGY-174 silent.
//
// Profile and level are not guaranteed to match: a remux copies the source's
// own, and nothing stops a source from exceeding Main 10 @ 5.1 (a level 6.x
// encode, say). This probe is a representative ceiling, not an enforced bound —
// past it the manifest is rejected the same way. The server-side "session
// encoded segments but never served one" warning is what makes that case
// audible; closing it properly means negotiating per item (ARGY-175).
export function supportsHevc(): boolean {
  if (typeof MediaSource === 'undefined' || !MediaSource.isTypeSupported) return false
  return MediaSource.isTypeSupported('video/mp4; codecs="hvc1.2.4.L153.B0"')
}

// supportsHevcInHardware reports MediaCapabilities' view of whether 10-bit HEVC
// decodes in hardware here, probed at the hardest realistic case (Main 10, level
// 5.1, 4K, ~20 Mbps) so a yes covers anything lighter.
//
// Read the answer asymmetrically. A **false** is meaningful: the browser has
// recorded decode stats on this device and they say this configuration drops
// frames or burns power. A **true** is weak — per spec, browsers report any
// supported configuration as smooth and powerEfficient *until stats have been
// recorded*, so it can simply mean "this device has never played one". The
// server treats it accordingly, as a veto rather than a licence (see
// planPlayback): a true only permits a 10-bit copy above 1080p, where we have
// observed such a copy playing smoothly.
//
// The value is therefore not stable — it can flip once the browser has watched a
// real decode, including between two starts of the same title. That is the point
// (it self-corrects downward), and the transcode session key covers method and
// codec, so a changed answer starts a new session rather than joining a stale
// one.
//
// Anything unexpected — no MediaCapabilities, a rejected configuration, a
// rejected promise — resolves false and leaves the 8-bit re-encode in place.
export async function supportsHevcInHardware(): Promise<boolean> {
  const mc = navigator.mediaCapabilities
  if (!mc?.decodingInfo) return false
  try {
    const info = await mc.decodingInfo({
      type: 'media-source',
      video: {
        contentType: 'video/mp4; codecs="hvc1.2.4.L153.B0"',
        width: 3840,
        height: 2160,
        bitrate: 20_000_000,
        framerate: 30,
      },
    })
    return info.supported && info.smooth && info.powerEfficient
  } catch {
    return false
  }
}

// startTranscode begins (or joins) a server-side HLS transcode for an item that
// can't be direct-played, returning the session + its playlist URL. It advertises
// the client's HEVC capability so 4K HEVC can be passed through (copied) rather
// than re-encoded, and whether that decode is in hardware so a 10-bit source can
// keep its bit depth and HDR.
//
// burnInSubtitle names an image subtitle track (a SubtitleTrack with burnIn set)
// to paint into the video. It costs the passthrough — the server has to
// re-encode to draw on the frames — so it is sent only when the viewer picks
// such a track, and a different value starts a different session (ARGY-59).
//
// forceTranscode asks for a re-encode of a title the server would copy. It is
// sent only after this browser failed to buffer the copy (see bufferFullGuard),
// and it too starts a different session — the copy's id carries its method, so
// the forced start cannot rejoin the stream it is escaping (ARGY-355).
export async function startTranscode(
  itemId: string,
  startAt = 0,
  burnInSubtitle: string | null = null,
  forceTranscode = false,
): Promise<TranscodeSession | null> {
  const { data } = await api.POST('/api/v1/items/{itemId}/transcode', {
    params: { path: { itemId } },
    body: {
      startAt,
      hevc: supportsHevc(),
      hevcHardware: await supportsHevcInHardware(),
      ...(burnInSubtitle ? { burnInSubtitle } : {}),
      ...(forceTranscode ? { forceTranscode: true } : {}),
    },
  })
  return data ?? null
}

// stopTranscode tears a session down so the server frees it immediately rather
// than waiting for the idle reaper.
export async function stopTranscode(sessionId: string): Promise<void> {
  await api.DELETE('/api/v1/transcode/{sessionId}', { params: { path: { sessionId } } })
}

export async function getPlaybackInfo(itemId: string): Promise<PlaybackInfo | null> {
  const { data } = await api.GET('/api/v1/items/{itemId}/playback', {
    params: { path: { itemId } },
  })
  return data ?? null
}

// The stream endpoint authorizes via ?token= because an HTML5 <video> can't set
// the Authorization header.
export function streamUrl(itemId: string): string {
  return `/api/v1/items/${itemId}/stream?token=${encodeURIComponent(getToken() ?? '')}`
}

// listSubtitles returns the available subtitle tracks for an item (embedded text
// tracks + OpenSubtitles candidates when configured).
export async function listSubtitles(itemId: string): Promise<SubtitleTrack[]> {
  const { data } = await api.GET('/api/v1/items/{itemId}/subtitles', {
    params: { path: { itemId } },
  })
  return data ?? []
}

// subtitleUrl authorizes via ?token= for the same reason as the stream endpoint;
// we fetch it as text (with the bearer header) and serve a blob to the <track>.
export function subtitleUrl(itemId: string, trackId: string): string {
  return `/api/v1/items/${itemId}/subtitles/${encodeURIComponent(trackId)}?token=${encodeURIComponent(getToken() ?? '')}`
}

export async function getProgress(itemId: string): Promise<PlayState | null> {
  const { data } = await api.GET('/api/v1/items/{itemId}/progress', {
    params: { path: { itemId } },
  })
  return data ?? null
}

// How hard to try to read the saved position before giving up (ARGY-334):
// brief and bounded, so a bad link costs a couple of seconds, not a queue.
export type ProgressReadPolicy = {
  attempts: number
  attemptTimeoutMs: number
  retryDelayMs: number
}
export const PROGRESS_READ_POLICY: ProgressReadPolicy = {
  attempts: 2,
  attemptTimeoutMs: 6000,
  retryDelayMs: 1000,
}

// readSavedProgress reads the saved position and tells "could not be read" from
// "nothing saved". It resolves null only when the server answered that there is
// nothing (a 200 with no body, or 404); any other failure throws (an ApiError
// for an HTTP answer, the fetch error otherwise), so the player can stop
// instead of starting at 0:00 and writing over the viewer's real place. A hang
// is cut off after attemptTimeoutMs. 401 and 403 are answers the server will
// repeat, so they are not retried; a timeout, a dropped request or a 5xx gets
// one more try. (getProgress above swallows HTTP errors as null; this is the
// strict read for the player.)
export async function readSavedProgress(
  itemId: string,
  policy: ProgressReadPolicy = PROGRESS_READ_POLICY,
): Promise<PlayState | null> {
  let last: unknown = new Error('progress unreadable')
  for (let attempt = 0; attempt < policy.attempts; attempt++) {
    if (attempt > 0) await new Promise((r) => setTimeout(r, policy.retryDelayMs))
    const ctl = new AbortController()
    let timer: ReturnType<typeof setTimeout> | undefined
    const timedOut = new Promise<never>((_, reject) => {
      timer = setTimeout(() => {
        ctl.abort()
        reject(new Error('progress read timed out'))
      }, policy.attemptTimeoutMs)
    })
    try {
      const res = await Promise.race([
        api.GET('/api/v1/items/{itemId}/progress', {
          params: { path: { itemId } },
          signal: ctl.signal,
        }),
        timedOut,
      ])
      const status = res.response?.status ?? (res.error ? 500 : 200)
      if (status === 404) return null
      if (status >= 200 && status < 300) return res.data ?? null
      last = new ApiError(status)
      if (status === 401 || status === 403) break
    } catch (e) {
      last = e
    } finally {
      clearTimeout(timer)
    }
  }
  throw last
}

export async function reportProgress(
  itemId: string,
  positionSeconds: number,
  durationSeconds?: number,
  keepalive = false,
): Promise<PlayState | null> {
  // The stored PlayState comes back so the caller can record its own echo
  // (updatedAt) and tell its writes from another device's (ARGY-295).
  const { data } = await api.PUT('/api/v1/items/{itemId}/progress', {
    params: { path: { itemId } },
    // keepalive: a paused player's liveness ping. The server keeps the session
    // alive but does not store the position (ARGY-289), so a stale pause cannot
    // overwrite progress another device has saved since.
    body: { positionSeconds, durationSeconds, ...(keepalive ? { keepalive: true } : {}) },
  })
  return data ?? null
}

export async function setWatched(itemId: string, watched: boolean): Promise<void> {
  await api.POST('/api/v1/items/{itemId}/watched', {
    params: { path: { itemId } },
    body: { watched },
  })
}

// setSeasonWatched marks every episode of a season watched/unwatched in one call
// (ARGY-109). Resume positions are left intact server-side; only the flag flips.
export async function setSeasonWatched(seasonId: string, watched: boolean): Promise<void> {
  await api.POST('/api/v1/seasons/{seasonId}/watched', {
    params: { path: { seasonId } },
    body: { watched },
  })
}

// setSeriesWatched marks every episode across all seasons of a series (ARGY-109).
export async function setSeriesWatched(seriesId: string, watched: boolean): Promise<void> {
  await api.POST('/api/v1/series/{seriesId}/watched', {
    params: { path: { seriesId } },
    body: { watched },
  })
}

// getContinue and getOnDeck throw ApiError on a non-OK answer, so Home can tell a
// refused request from an empty rail (ARGY-237).
export async function getContinue(): Promise<ContinueItem[]> {
  const { data, response } = await api.GET('/api/v1/continue')
  if (!response.ok) throw new ApiError(response.status)
  return data ?? []
}

// getOnDeck returns the next-up episode of each series the profile is current on
// (distinct from in-progress items, which are in getContinue).
export async function getOnDeck(): Promise<OnDeckItem[]> {
  const { data, response } = await api.GET('/api/v1/ondeck')
  if (!response.ok) throw new ApiError(response.status)
  return data ?? []
}

// getNextEpisode returns the episode that follows itemId in its series (across
// season boundaries), or null when there's nothing after it — the item is the
// last episode, or isn't a series episode at all. Powers player auto-advance.
//
// Only a 404 means "nothing follows". Any other non-OK answer throws, so the
// caller can tell "last episode" from "the lookup failed" and retry (ARGY-264);
// a network failure rejects out of fetch itself.
export async function getNextEpisode(itemId: string): Promise<OnDeckItem | null> {
  const { data, response } = await api.GET('/api/v1/items/{itemId}/next-episode', {
    params: { path: { itemId } },
  })
  if (response.status === 404) return null
  if (!response.ok) throw new ApiError(response.status)
  return data ?? null
}

// --- ABR throughput memory (ARGY-177) -----------------------------------------
// Module scope on purpose. Every seek and every auto-advance tears the hls.js
// instance down, and App.vue keys the player by route.fullPath — so auto-advance
// remounts PlayerView entirely and any component-scoped value would reset. Held
// here, a link measured once is not re-learned from scratch on each restart.
let measured = 0

// rememberBandwidth records a throughput figure hls.js actually measured.
// Callers must only pass an estimate taken after a fragment completed: with no
// samples, hls.bandwidthEstimate returns the configured default, and feeding
// that back as abrEwmaDefaultEstimate would suppress the manifest-derived seed
// for the rest of the session — pinning playback to the lowest rung on a link
// that was never measured.
export function rememberBandwidth(bps: number): void {
  if (Number.isFinite(bps) && bps > 0) measured = bps
}

// measuredBandwidth is the last measured throughput, or 0 if nothing has been
// measured yet in this page session.
export function measuredBandwidth(): number {
  return measured
}
