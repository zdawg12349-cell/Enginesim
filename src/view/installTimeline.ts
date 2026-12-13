// Choreography of one install or removal job, as pure functions of time (so
// the motion is the same however the frames fall, and tests can check it).
//
// Install:  pick the part up from the workbench, carry it over in an arc to
//           just off its seat, slide it home along its approach direction,
//           then run every fastener in torque order (finger-started bolts
//           spin down with ratchet clicks and a final torque click) and flash.
// Removal:  the reverse: fasteners loosen in reverse torque order, the part
//           slides out and is carried to the bench.
// A swap removes the old part, then installs the new one.
//
// Transforms are engine-space frames applied to the slot's parts (identity =
// installed). Fastener transforms are applied before a fastener's parts'
// home frames.

import { clamp } from "../util/math";
import { CF, V3 } from "./math3d";
import type { SlotBuild } from "./parts";

export interface FastenerInfo {
  seat: V3;
  axis: V3;
  length: number;
}

export interface PartInfo {
  /** Unit, engine space: direction the part arrives from. */
  approach: V3;
  /** Centroid of the installed part (engine space). */
  center: V3;
  /** How far off its seat the slide starts. */
  clearance: number;
  fasteners: FastenerInfo[];
}

export type EventKind = "lift" | "place" | "seat" | "ratchet" | "torque" | "loosen" | "remove" | "flash";

export interface TimelineEvent {
  /** Seconds from the job start. */
  time: number;
  kind: EventKind;
  part: "new" | "old";
  /** 0-based fastener index. */
  fastener?: number;
  /** Engine space. */
  position: V3;
}

export interface Sample {
  transform: CF;
  visible: boolean;
  /** Indexed by fastener (0-based). */
  fasteners: Map<number, CF>;
}

export interface Timeline {
  action: "Install" | "Remove";
  duration: number;
  /** Seconds spent removing the old part (0 if none). */
  removeTime: number;
  bench: CF;
  new?: PartInfo;
  old?: PartInfo;
  events: TimelineEvent[];
}

/** Share of a swap spent removing the old part (remove factor relative to the install time). */
export const REMOVE_SHARE = 0.55 / 1.55;
/** Turns a finger-started bolt makes as it runs down. */
export const TURNS = 5;
/** Fraction of the install spent on each phase. */
export const CARRY_END = 0.3;
export const SLIDE_END = 0.48;
export const BOLTS_END = 0.94;
/** Where parts wait on / return to the bench (bench-local offsets). */
export const PICKUP = new V3(-1.6, 0.3, 0);
export const DROP = new V3(2.2, 0.3, 0);

function smooth(t: number): number {
  const x = clamp(t, 0, 1);
  return x * x * (3 - 2 * x);
}

function easeOut(t: number): number {
  const x = clamp(t, 0, 1);
  return 1 - (1 - x) ** 3;
}

function cubic(a: V3, b: V3, c: V3, d: V3, t: number): V3 {
  const u = 1 - t;
  return a
    .mul(u * u * u)
    .add(b.mul(3 * u * u * t))
    .add(c.mul(3 * u * t * t))
    .add(d.mul(t * t * t));
}

/** `out` 0 = seated, 1 = backed out by its full length (finger-start). */
export function fastenerTransform(f: FastenerInfo, out: number): CF {
  const angle = out * TURNS * 2 * Math.PI;
  return CF.at(f.seat.add(f.axis.mul(f.length * out)))
    .mul(CF.fromAxisAngle(f.axis, angle))
    .mul(CF.at(f.seat.neg()));
}

function benchPoint(bench: CF, offset: V3): V3 {
  return bench.pointToWorld(offset);
}

/**
 * Carry path from a bench point to the approach point: straight up off the
 * bench, over at a height that clears the engine, and down onto the approach
 * point (higher the further it travels).
 */
function carry(info: PartInfo, benchAt: V3, t: number): V3 {
  const startOffset = benchAt.sub(info.center);
  const endOffset = info.approach.mul(info.clearance);
  const distance = endOffset.sub(startOffset).magnitude;
  const height = Math.max(startOffset.y, endOffset.y) + 1 + 0.1 * distance;
  const up1 = new V3(startOffset.x, height, startOffset.z);
  const up2 = new V3(endOffset.x, height, endOffset.z);
  return cubic(startOffset, up1, up2, endOffset, smooth(t));
}

/** Phase window of one fastener (1-based index) during the bolt phase. */
function boltWindow(index: number, count: number, from: number, to: number): [number, number] {
  const w = (to - from) / count;
  return [from + (index - 1) * w, from + index * w];
}

function clicksFor(windowSeconds: number): number {
  return clamp(Math.floor(windowSeconds / 0.14), 1, 4);
}

function buildEvents(tl: Timeline): void {
  const events = tl.events;
  const add = (time: number, kind: EventKind, part: "new" | "old", position: V3, fastener?: number): void => {
    events.push({ time, kind, part, position, fastener });
  };
  const old = tl.old;
  if (old) {
    const T = tl.removeTime;
    const n = old.fasteners.length;
    const boltEnd = n > 0 ? 0.4 : 0;
    for (let k = 1; k <= n; k++) {
      // Reverse torque order.
      const i = n - k + 1;
      const f = old.fasteners[i - 1];
      const [a, b] = boltWindow(k, n, 0, boltEnd);
      add(a * T, "loosen", "old", f.seat, i - 1);
      const clicks = clicksFor((b - a) * T * 0.75);
      for (let c = 1; c <= clicks; c++) add((a + ((b - a) * 0.75 * c) / (clicks + 1)) * T, "ratchet", "old", f.seat, i - 1);
    }
    add((boltEnd + 0.02) * T, "lift", "old", old.center);
    add(T, "remove", "old", benchPoint(tl.bench, DROP));
  }
  const fresh = tl.new;
  if (fresh) {
    const start = tl.removeTime;
    const T = tl.duration - start;
    const n = fresh.fasteners.length;
    const slideEnd = n > 0 ? SLIDE_END : 0.82;
    add(start, "lift", "new", benchPoint(tl.bench, PICKUP));
    add(start + slideEnd * T, "place", "new", fresh.center);
    fresh.fasteners.forEach((f, idx) => {
      const [a, b] = boltWindow(idx + 1, n, slideEnd, BOLTS_END);
      const runEnd = a + (b - a) * 0.75;
      const clicks = clicksFor((runEnd - a) * T);
      for (let c = 1; c <= clicks; c++) add(start + (a + ((runEnd - a) * c) / (clicks + 1)) * T, "ratchet", "new", f.seat, idx);
      add(start + (a + (b - a) * 0.88) * T, "torque", "new", f.seat, idx);
    });
    add(start + BOLTS_END * T, "seat", "new", fresh.center);
    add(start + 0.97 * T, "flash", "new", fresh.center);
  }
  // Stable sort keeps simultaneous events in the order they were added.
  events.sort((x, y) => x.time - y.time);
}

/** `fresh` describes the part being installed, `old` the part being removed (a swap has both). */
export function create(action: "Install" | "Remove", duration: number, bench: CF, fresh?: PartInfo, old?: PartInfo): Timeline {
  const d = Math.max(duration, 0.05);
  let removeTime = 0;
  if (old && fresh) removeTime = d * REMOVE_SHARE;
  else if (old) removeTime = d;
  const tl: Timeline = { action, duration: d, removeTime, bench, new: fresh, old, events: [] };
  buildEvents(tl);
  return tl;
}

/** Pose of the part being removed at `t` seconds. */
export function sampleOld(tl: Timeline, t: number): Sample {
  const old = tl.old;
  const fasteners = new Map<number, CF>();
  if (!old) return { transform: CF.identity, visible: false, fasteners };
  const T = Math.max(tl.removeTime, 1e-6);
  const u = t / T;
  if (u >= 1) return { transform: CF.identity, visible: false, fasteners };
  const n = old.fasteners.length;
  const boltEnd = n > 0 ? 0.4 : 0;
  for (let k = 1; k <= n; k++) {
    const i = n - k + 1;
    const [a, b] = boltWindow(k, n, 0, boltEnd);
    const out = clamp((u - a) / ((b - a) * 0.75), 0, 1);
    fasteners.set(i - 1, fastenerTransform(old.fasteners[i - 1], out));
  }
  let transform = CF.identity;
  const slideEnd = boltEnd + 0.22;
  if (u > boltEnd && u <= slideEnd) {
    const p = smooth((u - boltEnd) / (slideEnd - boltEnd));
    transform = CF.at(old.approach.mul(old.clearance * p));
  } else if (u > slideEnd) {
    const p = (u - slideEnd) / (1 - slideEnd);
    transform = CF.at(carry(old, benchPoint(tl.bench, DROP), 1 - p));
  }
  return { transform, visible: true, fasteners };
}

/** Pose of the part being installed at `t` seconds. */
export function sampleNew(tl: Timeline, t: number): Sample {
  const fresh = tl.new;
  const fasteners = new Map<number, CF>();
  if (!fresh) return { transform: CF.identity, visible: false, fasteners };
  const T = Math.max(tl.duration - tl.removeTime, 1e-6);
  const u = (t - tl.removeTime) / T;
  const n = fresh.fasteners.length;
  const slideEnd = n > 0 ? SLIDE_END : 0.82;
  // Fasteners: finger-started until their turn, then run down.
  fresh.fasteners.forEach((f, idx) => {
    const [a, b] = boltWindow(idx + 1, n, slideEnd, BOLTS_END);
    const runEnd = a + (b - a) * 0.75;
    const out = 1 - clamp((u - a) / (runEnd - a), 0, 1);
    fasteners.set(idx, fastenerTransform(f, out));
  });
  let transform: CF;
  if (u <= 0) {
    // Waiting on the bench while the old part comes off.
    transform = CF.at(benchPoint(tl.bench, PICKUP).sub(fresh.center));
  } else if (u < CARRY_END) {
    transform = CF.at(carry(fresh, benchPoint(tl.bench, PICKUP), u / CARRY_END));
  } else if (u < slideEnd) {
    const p = easeOut((u - CARRY_END) / (slideEnd - CARRY_END));
    transform = CF.at(fresh.approach.mul(fresh.clearance * (1 - p)));
  } else {
    transform = CF.identity;
  }
  return { transform, visible: true, fasteners };
}

/** Events in (t0, t1]. */
export function eventsBetween(tl: Timeline, t0: number, t1: number): TimelineEvent[] {
  const out: TimelineEvent[] = [];
  for (const event of tl.events) {
    if (event.time > t0 && event.time <= t1) out.push(event);
    else if (event.time > t1) break;
  }
  return out;
}

/** Describes a built slot for the timeline. */
export function partInfo(sb: SlotBuild, scale: number): PartInfo {
  let sum = V3.zero;
  let count = 0;
  for (const part of sb.parts) {
    sum = sum.add((sb.home.get(part) as CF).position);
    count += 1;
  }
  const center = count > 0 ? sum.div(count) : V3.zero;
  const approachDir = sb.approach.magnitude > 1e-6 ? sb.approach.unit : V3.Y;
  // Slide in from just beyond the part's own extent along the approach.
  let extent = 0;
  for (const part of sb.parts) {
    const cf = sb.home.get(part) as CF;
    const size = part.size;
    const reach =
      Math.abs(cf.rightVector.dot(approachDir)) * size.x +
      Math.abs(cf.upVector.dot(approachDir)) * size.y +
      Math.abs(cf.lookVector.dot(approachDir)) * size.z;
    extent = Math.max(extent, cf.position.sub(center).dot(approachDir) + reach / 2);
  }
  return {
    approach: approachDir,
    center,
    clearance: clamp(extent, 0.3, 4) + 0.45 * scale,
    fasteners: sb.fasteners.map((f) => ({ seat: f.seat, axis: f.axis, length: f.length })),
  };
}
