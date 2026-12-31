import { describe, expect, test } from 'bun:test'
import { PauseIntent } from '../src/lib/pauseIntent'

// The parts of a media element that matter here: a new source resets `paused`
// without an event, and play()/pause() fire one only when they change something.
class FakeElement {
  paused = true
  ended = false
  shown = false // what the button shows: PlayerView's `playing`
  constructor(private readonly intent: PauseIntent) {}
  play() {
    if (!this.paused) return
    this.paused = false
    this.ended = false
    this.shown = true
    this.intent.notePlay()
  }
  pause() {
    if (this.paused) return
    this.paused = true
    this.shown = false
    this.intent.notePause(this.ended)
  }
  runOut() {
    this.ended = true
    this.pause()
  }
  swapSource() {
    this.paused = true
    this.ended = false
  }
}

function setup() {
  const intent = new PauseIntent()
  const el = new FakeElement(intent)
  return {
    intent,
    el,
    press: () => {
      const action = intent.press(el.shown)
      el.shown = action === 'play'
      el[action]()
    },
    // What PlayerView does when the new source is ready.
    sourceReady: () => {
      if (intent.shouldPlay) el.play()
    },
  }
}

describe('PauseIntent', () => {
  test('a first start plays', () => {
    const p = setup()
    p.intent.start()
    p.el.swapSource()
    p.sourceReady()
    expect(p.el.paused).toBe(false)
  })

  test('pressing play while the first stream is being prepared still plays', () => {
    const p = setup()
    p.intent.start()
    p.press()
    p.el.swapSource()
    p.sourceReady()
    expect(p.el.paused).toBe(false)
  })

  test('a restart the viewer did not pause plays again', () => {
    const p = setup()
    p.el.play()
    p.el.swapSource()
    p.sourceReady()
    expect(p.el.paused).toBe(false)
  })

  test('a skip while paused stays paused through one restart and the next', () => {
    const p = setup()
    p.el.play()
    p.press()
    for (let i = 0; i < 2; i++) {
      p.el.swapSource()
      p.sourceReady()
      expect(p.el.paused).toBe(true)
    }
    p.press()
    expect(p.el.paused).toBe(false)
    p.el.swapSource()
    p.sourceReady()
    expect(p.el.paused).toBe(false)
  })

  test('a pause from a media key counts as the viewer pausing', () => {
    const p = setup()
    p.el.play()
    p.el.pause()
    p.el.swapSource()
    p.sourceReady()
    expect(p.el.paused).toBe(true)
  })

  test('pressing pause while a restart is running holds', () => {
    const p = setup()
    p.el.play()
    p.el.swapSource()
    p.press()
    p.sourceReady()
    expect(p.el.paused).toBe(true)
  })

  test('pressing play while a paused restart is running plays', () => {
    const p = setup()
    p.el.play()
    p.press()
    p.el.swapSource()
    p.press()
    p.el.swapSource() // hls.js attaches after the press
    p.sourceReady()
    expect(p.el.paused).toBe(false)
  })

  test('a file that ran out is not a pause: seeking back plays', () => {
    const p = setup()
    p.el.play()
    p.el.runOut()
    p.el.swapSource()
    p.sourceReady()
    expect(p.el.paused).toBe(false)
  })

  test('a deliberate start clears an earlier pause', () => {
    const p = setup()
    p.el.play()
    p.press()
    p.intent.start()
    p.el.swapSource()
    p.sourceReady()
    expect(p.el.paused).toBe(false)
  })
})
