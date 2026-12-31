// placeCheck decides whether another device has moved the viewer's place since
// this player loaded (ARGY-296, subtask of ARGY-288). ARGY-297 runs it when the
// viewer presses Play and shows the prompt; nothing calls `check` before then.
//
// "Moved" means forward (the plan's first ruling): a rewind elsewhere is not
// reported. Everything here fails open. A request that fails, is slow or leaves
// a doubt means "not moved", and Play carries on as it always has.

export const PLACE_CHECK_MIN_PAUSE_MS = 30_000
export const PLACE_AHEAD_SLACK_S = 30
export const PLACE_CHECK_TIMEOUT_MS = 3_000

interface Saved {
  positionSeconds: number
  watched: boolean
  updatedAt?: string | null
}

interface EpisodeEntry {
  id: string
  seriesId?: string | null
  seasonNumber?: number | null
  episodeNumber?: number | null
}

export interface ContinueEntry extends EpisodeEntry {
  positionSeconds: number
  episodeTitle?: string | null
  lastPlayedDevice?: { name: string } | null
}

export interface OnDeckEntry extends EpisodeEntry {
  title?: string | null
}

/** A series' single entry in /continue and in /ondeck; null when it has none. */
export interface SeriesPlace {
  continueItem: ContinueEntry | null
  onDeck: OnDeckEntry | null
}

export interface PlaceTarget {
  itemId: string
  /** Null when only the target's own saved progress knows. */
  positionSeconds: number | null
  seasonNumber: number | null
  episodeNumber: number | null
  title: string | null
  /** Only when the server names the device; never guessed. */
  deviceName: string | null
}

export type PlaceDecision =
  | { moved: false }
  | { moved: true; kind: 'same-item' | 'other-episode'; target: PlaceTarget }

export interface PlaceInput {
  /** seasonNumber/episodeNumber are the first episode's for a combined rip. */
  item: { id: string; seasonNumber?: number | null; episodeNumber?: number | null }
  localPosition: number
  /**
   * updatedAt of the newest place this page knows of: the one it loaded, or its
   * own last accepted write. Null: the server held nothing. Undefined: unknown.
   */
  knownAt: string | null | undefined
  /** This player marked the item watched itself, at the end of the file. */
  finishedHere: boolean
  next: OnDeckEntry | null
  /** Undefined when it could not be read. */
  fresh: Saved | undefined
  before: SeriesPlace | undefined
  now: SeriesPlace | undefined
}

const NOT_MOVED: PlaceDecision = { moved: false }

// True once a paused player has been idle long enough for a check to be worth
// its requests.
export function idleLongEnough(pausedSince: number | null, now: number): boolean {
  return pausedSince !== null && now - pausedSince >= PLACE_CHECK_MIN_PAUSE_MS
}

function ordinal(e: { seasonNumber?: number | null; episodeNumber?: number | null }) {
  return e.seasonNumber == null || e.episodeNumber == null
    ? null
    : e.seasonNumber * 1000 + e.episodeNumber
}

function targetOf(
  e: EpisodeEntry,
  positionSeconds: number | null,
  title?: string | null,
  deviceName?: string | null,
): PlaceTarget {
  return {
    itemId: e.id,
    positionSeconds,
    seasonNumber: e.seasonNumber ?? null,
    episodeNumber: e.episodeNumber ?? null,
    title: title ?? null,
    deviceName: deviceName ?? null,
  }
}

// laterEpisode finds the later episode the series has moved to since `before`.
// Continue is asked first: when both rows have a later episode, the one being
// watched is the place, and On Deck has skipped past it.
function laterEpisode(i: PlaceInput): PlaceTarget | null {
  const here = ordinal(i.item)
  if (here === null || !i.before || !i.now) return null
  // A combined rip backs several episodes with one item, so the id is compared too.
  const later = (e: EpisodeEntry) => e.id !== i.item.id && (ordinal(e) ?? -1) > here

  const c = i.now.continueItem
  const was = i.before.continueItem
  if (c && later(c) && (c.id !== was?.id || c.positionSeconds !== was.positionSeconds)) {
    return targetOf(c, c.positionSeconds, c.episodeTitle, c.lastPlayedDevice?.name)
  }
  const d = i.now.onDeck
  if (d && later(d) && d.id !== i.before.onDeck?.id) return targetOf(d, null, d.title)
  return null
}

export function decidePlace(i: PlaceInput): PlaceDecision {
  const { fresh } = i
  if (!fresh) return NOT_MOVED

  const freshAt = fresh.updatedAt ? Date.parse(fresh.updatedAt) : NaN
  const foreign =
    i.knownAt !== undefined &&
    !Number.isNaN(freshAt) &&
    (i.knownAt === null || freshAt > Date.parse(i.knownAt))

  // Finishing the episode here changes the series' rows too: On Deck moves on and
  // Continue falls back to an older episode. None of that is another device.
  if (fresh.watched && (!foreign || i.finishedHere)) return NOT_MOVED

  const episode = laterEpisode(i)
  if (episode) return { moved: true, kind: 'other-episode', target: episode }

  if (!foreign) return NOT_MOVED
  if (fresh.watched && i.next) {
    return { moved: true, kind: 'other-episode', target: targetOf(i.next, null, i.next.title) }
  }
  if (!fresh.watched && fresh.positionSeconds <= i.localPosition + PLACE_AHEAD_SLACK_S) {
    return NOT_MOVED
  }
  // Further into this item, or finished with nothing after it (a film, the last
  // episode): the other device's position in this item is all there is to offer.
  const c = i.now?.continueItem
  const device = c?.id === i.item.id ? c.lastPlayedDevice?.name : null
  return {
    moved: true,
    kind: 'same-item',
    target: targetOf(i.item, fresh.positionSeconds, null, device),
  }
}

export interface PlaceCheckDeps {
  getProgress: (itemId: string) => Promise<Saved | null>
  getContinue: () => Promise<ContinueEntry[]>
  getOnDeck: () => Promise<OnDeckEntry[]>
  timeoutMs?: number
}

export class PlaceCheck {
  private seriesId: string | null = null
  private before: SeriesPlace | undefined

  constructor(private readonly deps: PlaceCheckDeps) {}

  // snapshotSeries records where the series stood when the page loaded. A failed
  // read leaves it unknown, which turns the later-episode half off.
  async snapshotSeries(seriesId: string): Promise<void> {
    this.seriesId = seriesId
    this.before = await this.readSeries().catch(() => undefined)
  }

  async check(i: Omit<PlaceInput, 'fresh' | 'before' | 'now'>): Promise<PlaceDecision> {
    let timer: ReturnType<typeof setTimeout> | undefined
    const slow = new Promise<null>((resolve) => {
      timer = setTimeout(() => resolve(null), this.deps.timeoutMs ?? PLACE_CHECK_TIMEOUT_MS)
    })
    const reads = Promise.all([
      this.deps.getProgress(i.item.id).catch(() => null),
      this.before ? this.readSeries().catch(() => undefined) : undefined,
    ])
    try {
      const got = await Promise.race([reads, slow])
      if (!got) return NOT_MOVED
      return decidePlace({ ...i, fresh: got[0] ?? undefined, before: this.before, now: got[1] })
    } finally {
      clearTimeout(timer)
    }
  }

  private async readSeries(): Promise<SeriesPlace> {
    const [cont, deck] = await Promise.all([this.deps.getContinue(), this.deps.getOnDeck()])
    const mine = (e: EpisodeEntry) => e.seriesId === this.seriesId
    return { continueItem: cont.find(mine) ?? null, onDeck: deck.find(mine) ?? null }
  }
}
