// PauseIntent remembers whether the viewer paused, so a transcode restart can
// come back the way they left it (ARGY-323). The element cannot be asked: giving
// it a new source resets `paused` to true without firing `pause`, so after a
// restart a paused viewer and a playing one look the same.
//
// That silent reset is also what makes the `pause` event usable here. It fires
// for a real pause (the button, a media key, picture-in-picture) and when the
// file runs out, and never for a source swap or a rebuffer.

export class PauseIntent {
  private viewerPaused = false

  /** Whether a source that has just come up should start playing. */
  get shouldPlay(): boolean {
    return !this.viewerPaused
  }

  /** A deliberate start: first play, a resume choice, the next episode. */
  start(): void {
    this.viewerPaused = false
  }

  /** The element's `play` event. */
  notePlay(): void {
    this.viewerPaused = false
  }

  /** The element's `pause` event. Running out of file is not the viewer's pause. */
  notePause(ended: boolean): void {
    if (!ended) this.viewerPaused = true
  }

  /**
   * The play/pause button. It does what it shows, so it goes by the state on
   * screen: during a restart the element's own `paused` is only the reset.
   */
  press(shownPlaying: boolean): 'play' | 'pause' {
    this.viewerPaused = shownPlaying
    return shownPlaying ? 'pause' : 'play'
  }
}
