import { describe, expect, test } from 'bun:test'
import {
  BufferFullGuard,
  FAILURE_LIMIT,
  STARVED_FAILURE_LIMIT,
  UNBUFFERABLE_APPEND_BYTES,
  forwardBuffer,
  type BufferFull,
} from '../src/lib/bufferFullGuard'

// A refused append of an ordinary-sized main fragment with a healthy buffer;
// each test overrides what it is about.
const full = (over: Partial<BufferFull> = {}): BufferFull => ({
  parent: 'main',
  sn: 83,
  bytes: 67_000_000,
  forwardBuffer: 8,
  ...over,
})

describe('BufferFullGuard: size rule (ARGY-355)', () => {
  test('the constant is Firefox’s 150 MiB append limit', () => {
    expect(UNBUFFERABLE_APPEND_BYTES).toBe(157_286_400)
  })

  test('one byte over the limit is unbufferable on the first failure, whatever is buffered', () => {
    for (const forwardBuffer of [0, 0.5, 7.5, 60]) {
      const g = new BufferFullGuard()
      expect(g.noteBufferFull(full({ bytes: 157_286_401, forwardBuffer }))).toBe('size')
    }
  })

  test('exactly the limit is not, on the first failure', () => {
    for (const forwardBuffer of [0.6, 7.5, 60]) {
      const g = new BufferFullGuard()
      expect(g.noteBufferFull(full({ bytes: 157_286_400, forwardBuffer }))).toBeNull()
    }
    // Starved too: one starved failure is not three.
    expect(
      new BufferFullGuard().noteBufferFull(full({ bytes: 157_286_400, forwardBuffer: 0 })),
    ).toBeNull()
  })
})

describe('BufferFullGuard: count rules (ARGY-355)', () => {
  test('healthy failures do not count toward the starved three', () => {
    const g = new BufferFullGuard()
    // The run a healthy high-bitrate stream produces while hls.js lowers its target.
    for (let i = 0; i < 10; i++) expect(g.noteBufferFull(full({ forwardBuffer: 0.51 }))).toBeNull()
    // Then the buffer drains. The first starved failure is the first of three,
    // not "the third failure overall with a low buffer".
    expect(g.noteBufferFull(full({ forwardBuffer: 0.5 }))).toBeNull()
    expect(g.noteBufferFull(full({ forwardBuffer: 0.2 }))).toBeNull()
    expect(g.noteBufferFull(full({ forwardBuffer: 0 }))).toBe('starved')
  })

  test('three starved failures from the start', () => {
    const g = new BufferFullGuard()
    for (let i = 1; i < STARVED_FAILURE_LIMIT; i++) {
      expect(g.noteBufferFull(full({ forwardBuffer: 0 }))).toBeNull()
    }
    expect(g.noteBufferFull(full({ forwardBuffer: 0 }))).toBe('starved')
  })

  test('the 20th failure in any state, and not the 19th', () => {
    const g = new BufferFullGuard()
    for (let i = 1; i < FAILURE_LIMIT; i++)
      expect(g.noteBufferFull(full({ forwardBuffer: 30 }))).toBeNull()
    expect(FAILURE_LIMIT).toBe(20)
    expect(g.noteBufferFull(full({ forwardBuffer: 30 }))).toBe('count')
  })

  test('counts are per fragment', () => {
    const g = new BufferFullGuard()
    expect(g.noteBufferFull(full({ sn: 1, forwardBuffer: 0 }))).toBeNull()
    expect(g.noteBufferFull(full({ sn: 1, forwardBuffer: 0 }))).toBeNull()
    expect(g.noteBufferFull(full({ sn: 2, forwardBuffer: 0 }))).toBeNull()
    expect(g.noteBufferFull(full({ sn: 2, forwardBuffer: 0 }))).toBeNull()
    expect(g.noteBufferFull(full({ sn: 1, forwardBuffer: 0 }))).toBe('starved')
  })
})

describe('BufferFullGuard: keying (ARGY-355)', () => {
  const twoStarved = (g: BufferFullGuard, sn = 83) => {
    expect(g.noteBufferFull(full({ sn, forwardBuffer: 0 }))).toBeNull()
    expect(g.noteBufferFull(full({ sn, forwardBuffer: 0 }))).toBeNull()
  }

  test('the main fragment being buffered resets its counts', () => {
    const g = new BufferFullGuard()
    twoStarved(g)
    g.noteBuffered('main', 83)
    twoStarved(g)
    expect(g.noteBufferFull(full({ forwardBuffer: 0 }))).toBe('starved')
  })

  test('a different main fragment being buffered does not', () => {
    const g = new BufferFullGuard()
    twoStarved(g)
    g.noteBuffered('main', 82)
    expect(g.noteBufferFull(full({ forwardBuffer: 0 }))).toBe('starved')
  })

  test('an audio fragment with the same sequence number being buffered does not', () => {
    // A master with a separate audio group numbers its audio fragments on their
    // own, so audio fragment 83 is buffered while video fragment 83 is failing.
    const g = new BufferFullGuard()
    twoStarved(g)
    g.noteBuffered('audio', 83)
    expect(g.noteBufferFull(full({ forwardBuffer: 0 }))).toBe('starved')
  })

  test('a buffer-full whose parent is not main is ignored', () => {
    const g = new BufferFullGuard()
    for (let i = 0; i < FAILURE_LIMIT + 5; i++) {
      expect(
        g.noteBufferFull(full({ parent: 'audio', forwardBuffer: 0, bytes: 200_000_000 })),
      ).toBeNull()
    }
    // ...and leaves the main fragment of that number untouched.
    twoStarved(g)
    expect(g.noteBufferFull(full({ forwardBuffer: 0 }))).toBe('starved')
  })

  test('answers once: a failure after the verdict is not a second verdict', () => {
    const g = new BufferFullGuard()
    expect(g.noteBufferFull(full({ bytes: 168_163_524 }))).toBe('size')
    expect(g.noteBufferFull(full({ bytes: 168_163_524 }))).toBeNull()
    expect(g.noteBufferFull(full({ sn: 84, bytes: 168_163_524, forwardBuffer: 0 }))).toBeNull()
  })
})

describe('forwardBuffer', () => {
  const ranges = (...r: [number, number][]) => ({
    length: r.length,
    start: (i: number) => r[i][0],
    end: (i: number) => r[i][1],
  })

  test('seconds from the playhead to the end of its range', () => {
    expect(forwardBuffer(ranges([0, 8]), 0.5)).toBeCloseTo(7.5)
    expect(forwardBuffer(ranges([0, 4], [10, 30]), 12)).toBeCloseTo(18)
  })

  test('zero at the end of the buffer, in a gap, and with nothing buffered', () => {
    expect(forwardBuffer(ranges([0, 8]), 8)).toBe(0)
    expect(forwardBuffer(ranges([0, 4], [10, 30]), 6)).toBe(0)
    expect(forwardBuffer(ranges(), 3)).toBe(0)
  })

  test('a playhead a hair before the first range still counts', () => {
    expect(forwardBuffer(ranges([0.02, 4.02]), 0)).toBeCloseTo(4.02)
  })
})
