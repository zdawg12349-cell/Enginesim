// Throttle and launch control for the engine on the stand.
//
// Sources (the strongest wins):
//   keyboard: W = full throttle, hold Shift for half; 1..9 set a held part
//             throttle, 0 releases it; Space = launch (two-step) while held;
//   gamepad:  right trigger = analog throttle, X (Xbox) / Square = launch;
//   touch / mouse: the on-screen pedal (setPedal) and LAUNCH button.
// The pedal value eases at a finite rate like a real foot, so the blow-off
// valve and wastegate have something to react to. The game validates the
// value (0..1) and ignores it during a dyno run.

import { isTyping } from "../view/camera";

export const RISE_RATE = 7; // throttle fraction per second (pedal down)
export const FALL_RATE = 10; // pedal released

export interface Sources {
  key: number;
  hold: number;
  gamepad: number;
  pedal: number;
  launch: boolean;
}

/** Target throttle: the strongest active source. */
export function target(s: Sources): number {
  return Math.min(1, Math.max(0, s.key, s.hold, s.gamepad, s.pedal));
}

export function advance(value: number, goal: number, dt: number): number {
  if (goal > value) return Math.min(goal, value + RISE_RATE * dt);
  return Math.max(goal, value - FALL_RATE * dt);
}

const HOLD_KEYS: Record<string, number> = {
  Digit1: 0.1,
  Digit2: 0.2,
  Digit3: 0.3,
  Digit4: 0.4,
  Digit5: 0.5,
  Digit6: 0.6,
  Digit7: 0.7,
  Digit8: 0.8,
  Digit9: 0.9,
  Digit0: 0,
  Numpad1: 0.1,
  Numpad2: 0.2,
  Numpad3: 0.3,
  Numpad4: 0.4,
  Numpad5: 0.5,
  Numpad6: 0.6,
  Numpad7: 0.7,
  Numpad8: 0.8,
  Numpad9: 0.9,
  Numpad0: 0,
};

export class ThrottleInput {
  readonly sources: Sources = { key: 0, hold: 0, gamepad: 0, pedal: 0, launch: false };
  value = 0;
  launch = false;
  private w = false;
  private shift = false;
  private space = false;
  private padLaunch = false;
  private buttonLaunch = false;
  private detach: (() => void)[] = [];

  /** Listens to the keyboard on window. */
  bind(): void {
    const down = (e: KeyboardEvent): void => {
      if (isTyping(e) || e.ctrlKey || e.metaKey || e.altKey) return;
      if (e.code === "KeyW") {
        this.w = true;
        e.preventDefault();
      } else if (e.code === "Space") {
        this.space = true;
        e.preventDefault();
      } else if (e.key === "Shift") this.shift = true;
      else if (Object.prototype.hasOwnProperty.call(HOLD_KEYS, e.code)) {
        this.sources.hold = HOLD_KEYS[e.code];
        e.preventDefault();
      } else return;
      this.refreshKeys();
    };
    const up = (e: KeyboardEvent): void => {
      if (e.code === "KeyW") this.w = false;
      else if (e.code === "Space") this.space = false;
      else if (e.key === "Shift") this.shift = false;
      else return;
      this.refreshKeys();
    };
    const blur = (): void => this.release();
    window.addEventListener("keydown", down);
    window.addEventListener("keyup", up);
    window.addEventListener("blur", blur);
    this.detach.push(() => {
      window.removeEventListener("keydown", down);
      window.removeEventListener("keyup", up);
      window.removeEventListener("blur", blur);
    });
  }

  private refreshKeys(): void {
    this.sources.key = this.w ? (this.shift ? 0.5 : 1) : 0;
    this.sources.launch = this.space || this.padLaunch || this.buttonLaunch;
  }

  /** On-screen pedal travel (0..1). */
  setPedal(v: number): void {
    this.sources.pedal = Number.isFinite(v) ? Math.min(1, Math.max(0, v)) : 0;
  }

  setLaunchButton(on: boolean): void {
    this.buttonLaunch = on;
    this.refreshKeys();
  }

  /** Releases every source (the pedal returns to idle). */
  release(): void {
    this.w = false;
    this.shift = false;
    this.space = false;
    this.padLaunch = false;
    this.buttonLaunch = false;
    this.sources.hold = 0;
    this.sources.gamepad = 0;
    this.sources.pedal = 0;
    this.refreshKeys();
  }

  private pollGamepad(): void {
    if (typeof navigator === "undefined" || !navigator.getGamepads) return;
    let trigger = 0;
    let launch = false;
    for (const pad of navigator.getGamepads()) {
      if (!pad || !pad.connected) continue;
      const rt = pad.buttons[7];
      if (rt) trigger = Math.max(trigger, rt.value > 0.02 ? rt.value : 0);
      if (pad.buttons[2]?.pressed) launch = true;
    }
    this.sources.gamepad = trigger;
    if (launch !== this.padLaunch) {
      this.padLaunch = launch;
      this.refreshKeys();
    }
  }

  /** Advances the pedal; returns [throttle, launch]. */
  step(dt: number): [number, boolean] {
    this.pollGamepad();
    this.value = advance(this.value, target(this.sources), dt);
    this.launch = this.sources.launch;
    return [this.value, this.launch];
  }

  dispose(): void {
    for (const fn of this.detach) fn();
    this.detach = [];
  }
}

/** Pedal travel from a pointer's Y position on the pedal (top = full). */
export function pedalValue(y: number, top: number, height: number): number {
  if (!(height > 0) || !Number.isFinite(y)) return 0;
  return Math.min(1, Math.max(0, 1 - (y - top) / height));
}
