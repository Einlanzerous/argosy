import { describe, expect, test } from 'bun:test'
import {
  PLACE_CHECK_MIN_PAUSE_MS,
  PlaceCheck,
  decidePlace,
  idleLongEnough,
  type ContinueEntry,
  type OnDeckEntry,
  type PlaceInput,
  type SeriesPlace,
} from '../src/lib/placeCheck'

// ARGY-296: has another device moved the place since this player loaded?

const T0 = '2026-12-01T20:00:00.000001Z'
const T1 = '2026-12-01T21:00:00Z'

const cont = (n: number, positionSeconds = 100, over: Partial<ContinueEntry> = {}) => ({
  id: `e${n}`,
  seriesId: 's',
  seasonNumber: 1,
  episodeNumber: n,
  positionSeconds,
  ...over,
})
const deck = (n: number, over: Partial<OnDeckEntry> = {}) => ({
  id: `e${n}`,
  seriesId: 's',
  seasonNumber: 1,
  episodeNumber: n,
  title: `Ep ${n}`,
  ...over,
})
const place = (c: ContinueEntry | null, d: OnDeckEntry | null): SeriesPlace => ({
  continueItem: c,
  onDeck: d,
})

// E1 paused at 600 s, which is also what the server holds.
const input = (over: Partial<PlaceInput> = {}): PlaceInput => ({
  item: { id: 'e1', seasonNumber: 1, episodeNumber: 1 },
  localPosition: 600,
  knownAt: T0,
  finishedHere: false,
  next: deck(2),
  fresh: { positionSeconds: 600, watched: false, updatedAt: T0 },
  before: place(cont(1, 600), null),
  now: place(cont(1, 600), null),
  ...over,
})
const saved = (positionSeconds: number, watched = false, updatedAt: string | null = T1) => ({
  positionSeconds,
  watched,
  updatedAt,
})

describe('decidePlace: the same item', () => {
  test('unchanged is not moved', () => {
    expect(decidePlace(input())).toEqual({ moved: false })
  })

  test('forward on another device is moved, naming the device when the server does', () => {
    const now = place(cont(1, 1800, { lastPlayedDevice: { name: 'Pixel' } }), null)
    expect(decidePlace(input({ fresh: saved(1800), now }))).toMatchObject({
      moved: true,
      kind: 'same-item',
      target: { itemId: 'e1', positionSeconds: 1800, deviceName: 'Pixel' },
    })
    expect(decidePlace(input({ fresh: saved(1800), now: undefined }))).toMatchObject({
      moved: true,
      target: { deviceName: null },
    })
  })

  test('within the slack, or a rewind, is not moved', () => {
    expect(decidePlace(input({ fresh: saved(630) })).moved).toBe(false)
    expect(decidePlace(input({ fresh: saved(631) })).moved).toBe(true)
    expect(decidePlace(input({ fresh: saved(60) })).moved).toBe(false)
  })

  test('our own echo is not moved, however far ahead it is', () => {
    expect(decidePlace(input({ knownAt: T1, fresh: saved(1800) })).moved).toBe(false)
  })

  test('nothing saved at load, then a foreign write, is moved', () => {
    expect(decidePlace(input({ knownAt: null, fresh: saved(1800) })).moved).toBe(true)
  })

  test('an unknown starting place never prompts', () => {
    expect(decidePlace(input({ knownAt: undefined, fresh: saved(1800) })).moved).toBe(false)
  })

  test('finished elsewhere points at the next episode', () => {
    expect(decidePlace(input({ fresh: saved(2500, true) }))).toMatchObject({
      moved: true,
      kind: 'other-episode',
      target: { itemId: 'e2', positionSeconds: null, episodeNumber: 2, title: 'Ep 2' },
    })
  })

  test('the last episode finished elsewhere falls back to its own position', () => {
    expect(decidePlace(input({ next: null, fresh: saved(2500, true) }))).toMatchObject({
      moved: true,
      kind: 'same-item',
      target: { itemId: 'e1', positionSeconds: 2500 },
    })
  })
})

describe('decidePlace: a later episode', () => {
  test('watched on, and now in progress further along, targets that episode', () => {
    const now = place(cont(4, 250, { episodeTitle: 'Four' }), null)
    expect(decidePlace(input({ fresh: saved(2500, true), now }))).toMatchObject({
      moved: true,
      kind: 'other-episode',
      target: { itemId: 'e4', positionSeconds: 250, episodeNumber: 4, title: 'Four' },
    })
  })

  test('a later episode finished elsewhere shows as On Deck while ours is still in Continue', () => {
    const now = place(cont(1, 600), deck(3))
    expect(decidePlace(input({ now }))).toMatchObject({ moved: true, target: { itemId: 'e3' } })
  })

  test('Continue wins when On Deck has skipped past a fresh start', () => {
    const now = place(cont(4, 10), deck(5))
    expect(decidePlace(input({ now }))).toMatchObject({ moved: true, target: { itemId: 'e4' } })
  })

  test('a later entry that was already there at load is a rewatch, not a move', () => {
    const same = place(cont(5, 300), null)
    expect(decidePlace(input({ before: same, now: same })).moved).toBe(false)
    const onDeck = place(null, deck(6))
    expect(decidePlace(input({ before: onDeck, now: onDeck })).moved).toBe(false)
  })

  test('that same entry played further is a move', () => {
    const before = place(cont(5, 300), null)
    const now = place(cont(5, 900), null)
    expect(decidePlace(input({ before, now })).moved).toBe(true)
  })

  test('an earlier episode on the other device is not moved', () => {
    const item = { id: 'e3', seasonNumber: 1, episodeNumber: 3 }
    const now = place(cont(2, 900), null)
    expect(decidePlace(input({ item, before: place(cont(3), null), now })).moved).toBe(false)
  })

  test('a season boundary counts as later', () => {
    const item = { id: 'e10', seasonNumber: 1, episodeNumber: 10 }
    const now = place(cont(1, 90, { id: 's2e1', seasonNumber: 2 }), null)
    expect(decidePlace(input({ item, now }))).toMatchObject({ target: { itemId: 's2e1' } })
  })

  test('a combined rip is never later than itself', () => {
    const now = place(cont(2, 90, { id: 'e1' }), null)
    expect(decidePlace(input({ now })).moved).toBe(false)
  })

  test('finishing the episode here is not a move, whatever it does to the rows', () => {
    // The threshold write (our echo), and the mark-watched at the end of the file,
    // whose updatedAt we never see.
    const now = place(cont(3, 700), deck(2))
    expect(decidePlace(input({ knownAt: T1, fresh: saved(2500, true), now })).moved).toBe(false)
    expect(decidePlace(input({ finishedHere: true, fresh: saved(2500, true), now })).moved).toBe(
      false,
    )
  })

  test('without a snapshot, or for a film, only the item itself counts', () => {
    const now = place(cont(4), null)
    expect(decidePlace(input({ before: undefined, now })).moved).toBe(false)
    expect(decidePlace(input({ item: { id: 'e1' }, now })).moved).toBe(false)
  })
})

describe('idleLongEnough', () => {
  test('needs the full pause', () => {
    expect(idleLongEnough(null, 1e9)).toBe(false)
    expect(idleLongEnough(1000, 1000 + PLACE_CHECK_MIN_PAUSE_MS - 1)).toBe(false)
    expect(idleLongEnough(1000, 1000 + PLACE_CHECK_MIN_PAUSE_MS)).toBe(true)
  })
})

describe('PlaceCheck', () => {
  const ask = {
    item: { id: 'e1', seasonNumber: 1, episodeNumber: 1 },
    localPosition: 600,
    knownAt: T0,
    finishedHere: false,
    next: deck(2),
  }
  const rig = () => {
    const s = {
      progress: async () => saved(600, false, T0) as ReturnType<typeof saved> | null,
      cont: async () => [cont(9, 5, { seriesId: 'other' }), cont(1, 600)] as ContinueEntry[],
      deck: async () => [] as OnDeckEntry[],
      seriesReads: 0,
    }
    const check = new PlaceCheck({
      getProgress: () => s.progress(),
      getContinue: () => {
        s.seriesReads++
        return s.cont()
      },
      getOnDeck: () => s.deck(),
      timeoutMs: 40,
    })
    return { s, check }
  }
  const down = async () => {
    throw new Error('down')
  }

  test('compares against the snapshot, using this series only', async () => {
    const { s, check } = rig()
    await check.snapshotSeries('s')
    expect(await check.check(ask)).toEqual({ moved: false })
    s.cont = async () => [cont(9, 90, { seriesId: 'other' }), cont(4, 250)]
    expect(await check.check(ask)).toMatchObject({ moved: true, target: { itemId: 'e4' } })
  })

  test('with no series it reads only the item', async () => {
    const { s, check } = rig()
    s.progress = async () => saved(1800)
    expect((await check.check(ask)).moved).toBe(true)
    expect(s.seriesReads).toBe(0)
  })

  test('a failed snapshot turns the series half off and does not reject', async () => {
    const { s, check } = rig()
    const ok = s.cont
    s.cont = down
    await check.snapshotSeries('s')
    s.cont = async () => [...(await ok()).slice(0, 1), cont(4)]
    expect((await check.check(ask)).moved).toBe(false)
  })

  test('a failed series read still lets the item itself count', async () => {
    const { s, check } = rig()
    await check.snapshotSeries('s')
    s.deck = down
    s.progress = async () => saved(1800)
    expect(await check.check(ask)).toMatchObject({ moved: true, kind: 'same-item' })
  })

  test('fails open when progress cannot be read, or the answer is slow', async () => {
    const { s, check } = rig()
    await check.snapshotSeries('s')
    s.cont = async () => [cont(4)]
    s.progress = down
    expect(await check.check(ask)).toEqual({ moved: false })
    s.progress = async () => null
    expect(await check.check(ask)).toEqual({ moved: false })
    s.progress = () => new Promise(() => {})
    expect(await check.check(ask)).toEqual({ moved: false })
  })
})
