// Recognises a fragment the browser can never buffer (ARGY-355).
//
// A remux copies the video, so its segments cut only on the source's keyframes.
// A long GOP at a high bitrate then makes one segment bigger than the browser's
// whole video buffer: Firefox refuses any single append above 150 MiB with a
// QuotaExceededError, before it tries to evict anything. hls.js reports that as
// BUFFER_FULL_ERROR, which is never fatal and is not counted, drops the
// fragment, and loads it again — without limit, and with every response a 200.
// In production that was one 160 MB segment fetched 248 times while the player
// sat frozen and showed nothing.
//
// A buffer-full is not in itself a fault, though. The player asks hls.js to
// buffer far more than a browser holds, so a healthy high-bitrate stream raises
// a run of them on one fragment while hls.js halves its own target — ten in a
// row was measured on a 135 Mbps stream that then played normally. So a plain
// "N failures" rule either trips on healthy streams or lets a doomed one refetch
// for a long time. Three rules, each for a case the others miss:
//
//   size     The fragment is larger than any one append Firefox accepts. One
//            failure is enough; waiting cannot help. This is the production
//            case, and it costs a single fetch of the segment.
//   starved  Three failures that each happened with next to nothing buffered
//            ahead. The buffer refused the fragment with nothing left to play:
//            the fragment alone is too big for it, or the fragment plus the GOP
//            still in play (which a browser will not evict) is. Either way more
//            waiting frees nothing. Failures with a healthy buffer do not count
//            toward the three — those are the ordinary kind.
//   count    Twenty failures in any state. A paused player never starves, so
//            without this it would refetch until someone pressed play.
//
// The guard answers once. Whoever acts on the answer tears the player down on a
// later tick, and a second buffer-full landing in between must not be read as
// a second verdict.

/** The largest single append Firefox accepts into a video SourceBuffer: the
 * default of `media.mediasource.eviction_threshold.video`, 150 MiB. Measured in
 * Firefox 162: an append of exactly this size succeeds, one byte more throws. */
export const UNBUFFERABLE_APPEND_BYTES = 150 * 1024 * 1024

/** At or below this much buffered ahead of the playhead the player is starved.
 * The same figure hls.js uses to decide the playhead is "not buffered". */
export const STARVED_FORWARD_BUFFER_SECONDS = 0.5

/** Starved failures on one fragment before it is given up. */
export const STARVED_FAILURE_LIMIT = 3

/** Failures on one fragment, in any state, before it is given up: twice the
 * ten measured on a healthy stream. */
export const FAILURE_LIMIT = 20

export type UnbufferableRule = 'size' | 'starved' | 'count'

/** hls.js's name for the main (video) playlist in `parent` and `frag.type`. */
const MAIN = 'main'

export interface BufferFull {
  /** `data.parent` of the error: which playlist the fragment belongs to. */
  parent: string
  /** The fragment's sequence number (`'initSegment'` for an init segment). */
  sn: number | string
  /** Bytes loaded for the fragment. Argosy serves fMP4, which hls.js appends
   * whole, so this is also the size of the append that was refused. */
  bytes: number
  /** Seconds buffered ahead of the playhead when the append was refused. */
  forwardBuffer: number
}

interface Counts {
  total: number
  starved: number
}

export class BufferFullGuard {
  private readonly counts = new Map<string, Counts>()
  private answered = false

  /**
   * Records one refused append. Returns the rule that makes the fragment
   * unbufferable, or null while it may still get in. Returns a rule at most
   * once in the guard's life.
   *
   * Only the main playlist is considered, and counts are kept per main
   * fragment: a master with a separate audio rendition numbers its audio
   * fragments on their own, so a bare sequence number names two fragments.
   */
  noteBufferFull(e: BufferFull): UnbufferableRule | null {
    if (this.answered || e.parent !== MAIN) return null
    const key = String(e.sn)
    const c = this.counts.get(key) ?? { total: 0, starved: 0 }
    c.total++
    if (e.forwardBuffer <= STARVED_FORWARD_BUFFER_SECONDS) c.starved++
    this.counts.set(key, c)

    let rule: UnbufferableRule | null = null
    if (e.bytes > UNBUFFERABLE_APPEND_BYTES) rule = 'size'
    else if (c.starved >= STARVED_FAILURE_LIMIT) rule = 'starved'
    else if (c.total >= FAILURE_LIMIT) rule = 'count'
    if (rule) this.answered = true
    return rule
  }

  /** A fragment reached the buffer: whatever was refusing it has passed. */
  noteBuffered(type: string, sn: number | string): void {
    if (type !== MAIN) return
    this.counts.delete(String(sn))
  }
}

/** Seconds buffered ahead of `currentTime` in the range it sits in (0 when it
 * sits in none). `slack` forgives a playhead a hair before a range's start. */
export function forwardBuffer(
  buffered: { length: number; start(i: number): number; end(i: number): number },
  currentTime: number,
  slack = 0.1,
): number {
  for (let i = 0; i < buffered.length; i++) {
    if (buffered.start(i) <= currentTime + slack && buffered.end(i) >= currentTime) {
      return buffered.end(i) - currentTime
    }
  }
  return 0
}
