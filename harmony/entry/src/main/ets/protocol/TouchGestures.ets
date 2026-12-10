/**
 * Touch -> protocol state machine.
 *
 * Mirrors upstream Android/app/src/main/java/app/opendisplay/android/protocol/
 * TouchGestures.kt (142 lines, PR #188), so the receiver emits exactly the
 * down/up pairing that Mac/InputInjector.swift expects. That injector has NO
 * timeout and NO self-heal: it keeps a private `isDown` flag, turns every
 * `moved` into `leftMouseDragged` while it is set, and drops an `ended` that
 * arrives without a preceding `began`. A single lost `ended`/`cancelled`
 * therefore leaves the left button down forever -> AppKit's mouse/menu
 * tracking loop never exits -> the target app's main thread blocks until the
 * process is force-quit. That is the "drag a window into our display and the
 * app freezes" failure, 100% reproducible across apps.
 *
 * Pure logic: no ArkUI / platform imports. The view feeds GesturePoints and
 * injects a Scheduler. tests/touch-gestures.test.cjs runs against THIS file,
 * so the state machine cannot drift from its reference implementation.
 *
 * One deliberate hardening vs upstream: upstream down()/pointerDown() rely on
 * the view having called cancel() first. We retract a posted press inside
 * those methods too, because the cost of a missed cancel here is a wedged Mac
 * process (see above), not a stray click.
 */
export interface GesturePoint {
  /** Screen vp, used for slop and centroid deltas. */
  px: number;
  py: number;
  /** Normalized [0,1] in video space, used on the wire. */
  nx: number;
  ny: number;
}

export interface GestureOutput {
  touch(phase: string, x: number, y: number): void;
  scroll(dx: number, dy: number): void;
}

/** Timer abstraction so tests can drive the hold delay deterministically. */
export interface GestureScheduler {
  schedule(delayMs: number, action: () => void): number;
  cancel(handle: number): void;
}

export class TouchGestures {
  private readonly output: GestureOutput;
  private readonly scheduler: GestureScheduler;
  private readonly dragSlopPx: number;
  private readonly holdDelayMs: number;

  private pendingDown: GesturePoint | null = null;
  private downSent: boolean = false;
  private holdTimer: number = -1;
  private lastNorm: GesturePoint | null = null;
  private twoFinger: boolean = false;
  private lastCentroid: GesturePoint | null = null;

  constructor(output: GestureOutput, scheduler: GestureScheduler,
    dragSlopPx: number, holdDelayMs: number = 120) {
    this.output = output;
    this.scheduler = scheduler;
    this.dragSlopPx = dragSlopPx;
    this.holdDelayMs = holdDelayMs;
  }

  /** True while a press is being tracked (posted or still pending). */
  hasPendingPress(): boolean {
    return this.pendingDown !== null || this.downSent || this.twoFinger;
  }

  down(p: GesturePoint): void {
    // HARDENING: upstream relies on the view calling cancel() first. Retract
    // here too so a lost up can never leave InputInjector.isDown stuck.
    if (this.downSent) {
      const last = this.lastNorm ?? p;
      this.output.touch('cancelled', last.nx, last.ny);
    }
    this.discardPendingDown();
    this.twoFinger = false;
    this.lastCentroid = null;
    this.pendingDown = p;
    this.lastNorm = p;
    this.holdTimer = this.scheduler.schedule(this.holdDelayMs, () => {
      this.holdTimer = -1;
      this.commitPendingDown();
    });
  }

  /** A further finger landed; centroid of every finger currently down. */
  pointerDown(pointerCount: number, centroid: GesturePoint): void {
    if (this.downSent) {
      const last = this.lastNorm;
      if (last !== null) {
        this.output.touch('cancelled', last.nx, last.ny);
      }
    }
    this.discardPendingDown();
    if (pointerCount === 2 && !this.twoFinger) {
      this.twoFinger = true;
      // macOS scrolls whatever sits under the cursor; put it on the gesture.
      this.output.touch('moved', centroid.nx, centroid.ny);
    }
    this.lastCentroid = centroid;
  }

  /** A finger lifted while others stay down: re-seed the centroid. */
  pointerUp(): void {
    this.lastCentroid = null;
  }

  /**
   * `videoScale` is screen vp per video pixel. Scroll deltas go out in video
   * pixels with natural-scrolling sign (PROTOCOL.md 7).
   */
  move(pointerCount: number, primary: GesturePoint, centroid: GesturePoint,
    videoScale: number): void {
    if (this.twoFinger) {
      if (pointerCount < 2) return;
      const last = this.lastCentroid;
      this.lastCentroid = centroid;
      if (last === null || videoScale <= 0) return;
      const dx: number = (centroid.px - last.px) / videoScale;
      const dy: number = (centroid.py - last.py) / videoScale;
      if (dx !== 0 || dy !== 0) {
        this.output.scroll(dx, dy);
      }
      return;
    }
    this.lastNorm = primary;
    const pending = this.pendingDown;
    if (pending !== null && !this.downSent) {
      const ddx: number = primary.px - pending.px;
      const ddy: number = primary.py - pending.py;
      if (Math.sqrt(ddx * ddx + ddy * ddy) < this.dragSlopPx) {
        // Still deciding: a move without a down is mouseMoved on the Mac, so
        // a second finger can still turn this into a scroll.
        this.output.touch('moved', primary.nx, primary.ny);
        return;
      }
      this.commitPendingDown();
    }
    if (this.downSent) {
      this.output.touch('moved', primary.nx, primary.ny);
    }
  }

  up(p: GesturePoint): void {
    if (this.twoFinger) {
      this.twoFinger = false;
      this.lastCentroid = null;
      this.discardPendingDown();
      return;
    }
    // A tap: nothing was posted yet, so post the whole click now.
    if (this.pendingDown !== null && !this.downSent) {
      this.commitPendingDown();
    }
    if (this.downSent) {
      this.output.touch('ended', p.nx, p.ny);
    }
    this.discardPendingDown();
  }

  /** EVERY abnormal exit goes through here: it retracts a posted press. */
  cancel(): void {
    if (this.downSent) {
      const last = this.lastNorm;
      if (last !== null) {
        this.output.touch('cancelled', last.nx, last.ny);
      }
    }
    this.discardPendingDown();
    this.twoFinger = false;
    this.lastCentroid = null;
  }

  /** Emit the withheld `began` where the finger first landed. */
  private commitPendingDown(): void {
    const p = this.pendingDown;
    if (p === null || this.downSent) return;
    this.downSent = true;
    this.cancelHoldTimer();
    this.output.touch('began', p.nx, p.ny);
  }

  private discardPendingDown(): void {
    this.pendingDown = null;
    this.downSent = false;
    this.cancelHoldTimer();
  }

  private cancelHoldTimer(): void {
    if (this.holdTimer >= 0) {
      this.scheduler.cancel(this.holdTimer);
      this.holdTimer = -1;
    }
  }
}
