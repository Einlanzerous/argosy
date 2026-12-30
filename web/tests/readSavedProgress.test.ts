import { describe, expect, mock, test } from 'bun:test'

// ARGY-334: the player reads the saved position strictly. A failed read must
// not look like "no history" (the player would start at 0:00 and its progress
// report would overwrite the real place); only the server saying there is
// nothing counts as none.

type Step = (signal: AbortSignal | undefined) => Promise<unknown>
let steps: Step[] = []
let calls = 0

mock.module('@/api/client', () => ({
  api: {
    GET: async (_url: string, init: { signal?: AbortSignal }) => {
      const step = steps[Math.min(calls, steps.length - 1)]
      calls++
      return step(init.signal)
    },
    PUT: async () => ({ data: null }),
    POST: async () => ({ data: null }),
    DELETE: async () => ({ data: null }),
  },
  ApiError: class ApiError extends Error {
    constructor(readonly status: number) {
      super(`HTTP ${status}`)
    }
  },
  getToken: () => 'token',
}))

const { readSavedProgress } = await import('@/lib/playback')

const fast = { attempts: 2, attemptTimeoutMs: 40, retryDelayMs: 1 }
const http = (status: number, data?: unknown) => async () => ({
  data: status < 300 ? data : undefined,
  error: status < 300 ? undefined : {},
  response: { status },
})
const hang: Step = (signal) =>
  new Promise((_, reject) => signal?.addEventListener('abort', () => reject(new Error('aborted'))))
const drop: Step = async () => {
  throw new TypeError('NetworkError')
}
function script(...s: Step[]) {
  steps = s
  calls = 0
}

describe('readSavedProgress', () => {
  test('a 5xx is a failure, not "no history", and gets one retry', async () => {
    script(http(500))
    await expect(readSavedProgress('i', fast)).rejects.toMatchObject({ status: 500 })
    expect(calls).toBe(2)
  })

  test('a dropped request is a failure', async () => {
    script(drop)
    await expect(readSavedProgress('i', fast)).rejects.toBeInstanceOf(TypeError)
    expect(calls).toBe(2)
  })

  test('a request that hangs is cut off', async () => {
    script(hang)
    await expect(readSavedProgress('i', fast)).rejects.toThrow()
    expect(calls).toBe(2)
  })

  test('a transient failure is absorbed; Retry-style second read gets the place', async () => {
    script(http(503), http(200, { positionSeconds: 1234, watched: false }))
    const p = await readSavedProgress('i', fast)
    expect(p?.positionSeconds).toBe(1234)
  })

  test('after a failed read, reading again succeeds at the right place', async () => {
    script(http(500), http(500), http(200, { positionSeconds: 1234, watched: false }))
    await expect(readSavedProgress('i', fast)).rejects.toBeDefined()
    const p = await readSavedProgress('i', fast)
    expect(p?.positionSeconds).toBe(1234)
  })

  test('no history: an empty answer is null, and so is 404', async () => {
    script(http(200, { positionSeconds: 0, watched: false }))
    expect((await readSavedProgress('i', fast))?.positionSeconds).toBe(0)
    script(http(200, null))
    expect(await readSavedProgress('i', fast)).toBeNull()
    script(http(404))
    expect(await readSavedProgress('i', fast)).toBeNull()
    expect(calls).toBe(1)
  })

  test('401 and 403 fail at once, without a retry', async () => {
    script(http(403))
    await expect(readSavedProgress('i', fast)).rejects.toMatchObject({ status: 403 })
    expect(calls).toBe(1)
    script(http(401))
    await expect(readSavedProgress('i', fast)).rejects.toMatchObject({ status: 401 })
    expect(calls).toBe(1)
  })
})
