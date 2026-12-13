// Orbit camera for inspecting the engine on its stand: drag (any mouse
// button, or one finger) to rotate, wheel / pinch / +- keys to zoom, arrow
// keys to rotate. Focus moves smoothly between targets (the whole engine or
// one part).

import * as THREE from "three";
import { clamp } from "../util/math";
import { CF, V3 } from "./math3d";

export const MIN_DISTANCE = 3;
export const MAX_DISTANCE = 45;
export const MIN_PITCH = (-75 * Math.PI) / 180;
export const MAX_PITCH = (80 * Math.PI) / 180;
export const FLOOR_CLEARANCE = 0.6;
/** Radians per pixel of drag. */
export const DRAG_SPEED = (0.35 * Math.PI) / 180;
/** Radians per second with a key held. */
export const KEY_SPEED = (110 * Math.PI) / 180;
/** 1/s easing toward the target. */
export const FOLLOW = 10;

/** Camera frame for an orbit (pure). yaw 0 puts the camera on +Z of the focus. */
export function orbitCFrame(focus: V3, yaw: number, pitch: number, distance: number, floorY?: number): CF {
  const direction = new V3(Math.sin(yaw) * Math.cos(pitch), Math.sin(pitch), Math.cos(yaw) * Math.cos(pitch));
  let position = focus.add(direction.mul(distance));
  if (floorY !== undefined && position.y < floorY + FLOOR_CLEARANCE) position = new V3(position.x, floorY + FLOOR_CLEARANCE, position.z);
  return CF.lookAt(position, focus);
}

/** Yaw (about +Y) that puts the camera on the side a direction points to. */
export function yawToward(direction: V3): number {
  return Math.atan2(direction.x, direction.z);
}

export class OrbitCamera {
  readonly camera: THREE.PerspectiveCamera;
  focus = V3.zero;
  focusGoal = V3.zero;
  yaw = 0;
  yawGoal = 0;
  pitch = (20 * Math.PI) / 180;
  pitchGoal = (20 * Math.PI) / 180;
  distance = 16;
  distanceGoal = 16;
  floorY?: number = 0;
  shake = 0;
  reducedMotion = false;
  private shakeClock = 0;
  private keys = new Set<string>();
  private pointers = new Map<number, { x: number; y: number }>();
  private pinchStart?: { distance: number; goal: number };
  private dragMoved = 0;
  private detach: (() => void)[] = [];
  /** Called with a click (a press and release without a drag) at client coordinates. */
  onClick?: (x: number, y: number) => void;

  constructor(camera: THREE.PerspectiveCamera) {
    this.camera = camera;
  }

  rotateBy(dx: number, dy: number): void {
    this.yawGoal -= dx * DRAG_SPEED;
    this.pitchGoal = clamp(this.pitchGoal + dy * DRAG_SPEED, MIN_PITCH, MAX_PITCH);
  }

  /** Zoom by a fraction of the current distance (positive = out). */
  zoomBy(fraction: number): void {
    this.distanceGoal = clamp(this.distanceGoal * (1 + fraction), MIN_DISTANCE, MAX_DISTANCE);
  }

  /** Retargets the orbit. Undefined yaw/pitch keep the current angles. */
  orbit(focus: V3, distance?: number, yaw?: number, pitch?: number, floorY?: number): void {
    this.focusGoal = focus;
    if (distance !== undefined) this.distanceGoal = clamp(distance, MIN_DISTANCE, MAX_DISTANCE);
    if (yaw !== undefined) {
      // Turn the short way round.
      const delta = ((((yaw - this.yawGoal + Math.PI) % (2 * Math.PI)) + 2 * Math.PI) % (2 * Math.PI)) - Math.PI;
      this.yawGoal += delta;
    }
    if (pitch !== undefined) this.pitchGoal = clamp(pitch, MIN_PITCH, MAX_PITCH);
    this.floorY = floorY;
  }

  /** Jumps straight to the goals (no easing). */
  snap(): void {
    this.focus = this.focusGoal;
    this.yaw = this.yawGoal;
    this.pitch = this.pitchGoal;
    this.distance = this.distanceGoal;
  }

  /** Vibration of the running engine (0..1); ignored with reduced motion. */
  setShake(amount: number): void {
    this.shake = clamp(amount, 0, 1);
  }

  step(dt: number): void {
    const k = this.keys;
    if (k.size > 0) {
      const yaw = (k.has("ArrowLeft") ? 1 : 0) - (k.has("ArrowRight") ? 1 : 0);
      const pitch = (k.has("ArrowUp") ? 1 : 0) - (k.has("ArrowDown") ? 1 : 0);
      this.yawGoal += yaw * KEY_SPEED * dt;
      this.pitchGoal = clamp(this.pitchGoal + pitch * KEY_SPEED * dt, MIN_PITCH, MAX_PITCH);
      const zoom = (k.has("-") || k.has("_") ? 1 : 0) - (k.has("=") || k.has("+") ? 1 : 0);
      if (zoom !== 0) this.zoomBy(zoom * 1.2 * dt);
    }
    const f = 1 - Math.exp(-FOLLOW * dt);
    this.focus = this.focus.lerp(this.focusGoal, f);
    this.yaw += (this.yawGoal - this.yaw) * f;
    this.pitch += (this.pitchGoal - this.pitch) * f;
    this.distance += (this.distanceGoal - this.distance) * f;
    let cf = orbitCFrame(this.focus, this.yaw, this.pitch, this.distance, this.floorY);
    if (this.shake > 0.01 && !this.reducedMotion) {
      this.shakeClock += dt;
      const t = this.shakeClock;
      const a = this.shake * 0.012;
      cf = cf.mul(CF.angles(Math.sin(t * 61) * a, Math.sin(t * 47 + 1.3) * a, 0));
    }
    const m = new THREE.Matrix4().fromArray(cf.toArray());
    this.camera.matrix.copy(m);
    this.camera.matrix.decompose(this.camera.position, this.camera.quaternion, this.camera.scale);
    this.camera.updateMatrixWorld(true);
  }

  /** Listens to pointer, wheel and keyboard input on an element. */
  bind(element: HTMLElement): void {
    const down = (e: PointerEvent): void => {
      element.setPointerCapture?.(e.pointerId);
      this.pointers.set(e.pointerId, { x: e.clientX, y: e.clientY });
      this.dragMoved = 0;
      if (this.pointers.size === 2) {
        const [a, b] = [...this.pointers.values()];
        this.pinchStart = { distance: Math.hypot(a.x - b.x, a.y - b.y), goal: this.distanceGoal };
      }
    };
    const move = (e: PointerEvent): void => {
      const prev = this.pointers.get(e.pointerId);
      if (!prev) return;
      const next = { x: e.clientX, y: e.clientY };
      this.pointers.set(e.pointerId, next);
      if (this.pointers.size >= 2 && this.pinchStart) {
        const [a, b] = [...this.pointers.values()];
        const d = Math.max(10, Math.hypot(a.x - b.x, a.y - b.y));
        this.distanceGoal = clamp((this.pinchStart.goal * this.pinchStart.distance) / d, MIN_DISTANCE, MAX_DISTANCE);
        this.dragMoved += 10;
        return;
      }
      const dx = next.x - prev.x;
      const dy = next.y - prev.y;
      this.dragMoved += Math.abs(dx) + Math.abs(dy);
      this.rotateBy(dx, dy);
    };
    const up = (e: PointerEvent): void => {
      const was = this.pointers.get(e.pointerId);
      this.pointers.delete(e.pointerId);
      if (this.pointers.size < 2) this.pinchStart = undefined;
      if (was && this.dragMoved < 6 && this.pointers.size === 0 && e.type === "pointerup") this.onClick?.(e.clientX, e.clientY);
    };
    const wheel = (e: WheelEvent): void => {
      e.preventDefault();
      const delta = e.deltaMode === 1 ? e.deltaY * 16 : e.deltaY;
      this.zoomBy(clamp(delta / 600, -0.3, 0.3));
    };
    const keyDown = (e: KeyboardEvent): void => {
      if (isTyping(e)) return;
      if (["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "-", "_", "=", "+"].includes(e.key)) {
        this.keys.add(e.key);
        e.preventDefault();
      }
    };
    const keyUp = (e: KeyboardEvent): void => {
      this.keys.delete(e.key);
    };
    const blur = (): void => {
      this.keys.clear();
      this.pointers.clear();
    };
    element.addEventListener("pointerdown", down);
    element.addEventListener("pointermove", move);
    element.addEventListener("pointerup", up);
    element.addEventListener("pointercancel", up);
    element.addEventListener("wheel", wheel, { passive: false });
    window.addEventListener("keydown", keyDown);
    window.addEventListener("keyup", keyUp);
    window.addEventListener("blur", blur);
    this.detach.push(() => {
      element.removeEventListener("pointerdown", down);
      element.removeEventListener("pointermove", move);
      element.removeEventListener("pointerup", up);
      element.removeEventListener("pointercancel", up);
      element.removeEventListener("wheel", wheel);
      window.removeEventListener("keydown", keyDown);
      window.removeEventListener("keyup", keyUp);
      window.removeEventListener("blur", blur);
    });
  }

  dispose(): void {
    for (const fn of this.detach) fn();
    this.detach = [];
  }
}

/** Whether a key event belongs to a text field rather than the game. */
export function isTyping(e: KeyboardEvent): boolean {
  const t = e.target as HTMLElement | null;
  if (!t) return false;
  const tag = t.tagName;
  return tag === "INPUT" || tag === "TEXTAREA" || tag === "SELECT" || t.isContentEditable;
}
