// The engine sound mix as a pure function of the engine state (unit tested).
// EngineAudio applies the result to Web Audio nodes every frame.
//
// Twenty-one continuous layers per engine, each a seamless loop from the
// synthesised banks, grouped by where the sound comes from:
//   exhaust  : idle, on_low/mid/high (full load), off_low/mid/high (overrun),
//              hc_low/mid/high (high-lift cam), limiter
//   intake   : intake (induction roar + throttle hiss)
//   block    : mech (valvetrain, chain/gear whine, injectors), crank
//              (starter), fan, boil (overheating)
//   turbo    : turbo1, turbo2 (blade whine per unit), hiss (inlet air),
//              surge (compressor flutter)
//   wastegate: wastegate (vent hiss/roar)
// Loops are rendered at a reference RPM; playback rate = rpm / that.
// Neighbouring RPM loops cross-fade with equal power; load moves the mix
// between full-load and overrun loops. The muffler is a real low-pass and
// gain on the exhaust bus (spec.sound: mufflerHighCut, exhaustLevel), so
// changing or removing it changes what you hear.

import type { EngineDef } from "../data/engines";
import { VOLUME_KEYS, type VolumeKey } from "../game/profile";
import type { Spec } from "../sim/buildModel";
import { clamp } from "../util/math";
import type { RegionInfo } from "./synth";

export const LAYERS = [
  "idle",
  "on_low",
  "on_mid",
  "on_high",
  "off_low",
  "off_mid",
  "off_high",
  "hc_low",
  "hc_mid",
  "hc_high",
  "limiter",
  "intake",
  "mech",
  "crank",
  "fan",
  "boil",
  "turbo1",
  "turbo2",
  "hiss",
  "surge",
  "wastegate",
] as const;

export type LayerName = (typeof LAYERS)[number];
export type Bus = "exhaust" | "intake" | "block" | "turbo" | "wastegate" | "bov";
export const BUSES: Bus[] = ["exhaust", "intake", "block", "turbo", "wastegate", "bov"];

/** Emitter each layer plays from. */
export const BUS: Record<LayerName, Bus> = {
  idle: "exhaust",
  on_low: "exhaust",
  on_mid: "exhaust",
  on_high: "exhaust",
  off_low: "exhaust",
  off_mid: "exhaust",
  off_high: "exhaust",
  hc_low: "exhaust",
  hc_mid: "exhaust",
  hc_high: "exhaust",
  limiter: "exhaust",
  intake: "intake",
  mech: "block",
  crank: "block",
  fan: "block",
  boil: "block",
  turbo1: "turbo",
  turbo2: "turbo",
  hiss: "turbo",
  surge: "turbo",
  wastegate: "wastegate",
};

/** Settings slider per bus (every engine bus is also scaled by "engine"). */
export const CATEGORY: Record<Bus, "engine" | "exhaust" | "mechanical" | "turbo"> = {
  exhaust: "exhaust",
  intake: "engine",
  block: "mechanical",
  turbo: "turbo",
  wastegate: "turbo",
  bov: "turbo",
};

export const MAX_SPEED = 3;
export const MIN_SPEED = 0.25;
/** Tail-pipe level (spec.sound.exhaustLevel, dB re an open pipe) that plays
 *  at unity on the exhaust bus. */
export const EXHAUST_REFERENCE_DB = -14;
export const MAX_EXHAUST_GAIN = 3;

// Loudness of each loop family relative to full-load exhaust.
const IDLE_GAIN = 0.55;
const OFF_GAIN = 0.42;
const WHINE: Record<string, number> = { Small: 0.55, Medium: 0.75, Large: 1.0 };

export interface Point {
  rpm: number;
  on: LayerName;
  off?: LayerName;
  hc?: LayerName;
}

export interface Profile {
  engineId: string;
  /** RPM loop points (idle first). */
  points: Point[];
  /** Layer -> bank region key. */
  regions: Partial<Record<LayerName, string>>;
  /** Layer -> loop reference RPM. */
  refRpm: Partial<Record<LayerName, number>>;
  idleRpm: number;
  redline: number;
  diesel: boolean;
  /** Whine scale per turbo unit. */
  turbos: number[];
  exhaustGain: number;
  highCut: number;
  /** No muffler: unfiltered. */
  open: boolean;
  intakeGain: number;
  itb: boolean;
  mechGain: number;
  bovKind: string;
  wastegateVented: boolean;
  popGain: number;
  hasHighCam: boolean;
  lowShelfDb: number;
  midDb: number;
}

export interface Layer {
  volume: number;
  speed: number;
}

export interface Mix {
  layers: Record<LayerName, Layer>;
  exhaustCutoff: number;
  exhaustOpen: boolean;
  exhaustGain: number;
  lowShelfDb: number;
  midDb: number;
}

/** Telemetry the mix reads (a Snapshot, possibly hostile or partial). */
export type MixTelemetry = Partial<Record<string, unknown>>;

function num(v: unknown, fallback: number): number {
  return typeof v === "number" && Number.isFinite(v) ? v : fallback;
}

function clamp01(v: number): number {
  return clamp(v, 0, 1);
}

export type Lookup = (key: string) => RegionInfo | undefined;

/** Static sound profile of a build (undefined for an unknown build). */
export function profile(engine: EngineDef | undefined, spec: Spec | undefined, lookup: Lookup): Profile | undefined {
  if (!engine || !spec || !spec.sound) return undefined;
  const id = engine.id;
  const sound = spec.sound;
  let prefix = id;
  if (engine.sound.equalLengthFamily && sound.family === engine.sound.equalLengthFamily) prefix = id + ".EL";
  const regions: Partial<Record<LayerName, string>> = {};
  const refRpm: Partial<Record<LayerName, number>> = {};
  const add = (layer: LayerName, key: string): void => {
    const info = lookup(key);
    if (info) {
      regions[layer] = key;
      refRpm[layer] = info.rpm ?? 1;
    }
  };
  add("idle", prefix + ".idle");
  for (const band of ["low", "mid", "high"] as const) {
    add(`on_${band}`, `${prefix}.on_${band}`);
    add(`off_${band}`, `${prefix}.off_${band}`);
    add(`hc_${band}`, `${id}.HC.on_${band}`);
  }
  add("limiter", id + ".limiter");
  add("intake", id + ".intake");
  add("mech", id + ".mech");
  add("crank", id + ".crank");
  add("fan", "fan");
  add("boil", "boil");
  add("turbo1", "turbo_whistle");
  add("turbo2", "turbo_whistle");
  add("hiss", "spool_hiss");
  add("surge", "surge");
  add("wastegate", "wastegate");

  const points: Point[] = [];
  if (regions.idle) points.push({ rpm: refRpm.idle as number, on: "idle" });
  for (const band of ["low", "mid", "high"] as const) {
    const on: LayerName = `on_${band}`;
    if (regions[on]) {
      const off: LayerName = `off_${band}`;
      const hc: LayerName = `hc_${band}`;
      points.push({ rpm: refRpm[on] as number, on, off: regions[off] ? off : undefined, hc: regions[hc] ? hc : undefined });
    }
  }
  points.sort((a, b) => a.rpm - b.rpm);

  const turbos = (sound.turboWhines ?? []).map((w) => (Object.prototype.hasOwnProperty.call(WHINE, w) ? WHINE[w] : 0.7));
  const highCut = num(sound.mufflerHighCut, 16000);
  const exhaustLevel = num(sound.exhaustLevel, EXHAUST_REFERENCE_DB);
  const exhaustLinear = 10 ** ((exhaustLevel - EXHAUST_REFERENCE_DB) / 20);
  // Big pipes boom (low shelf); an open manifold is thin and raspy.
  // Chambered resonators cut the drone band.
  const lowShelf = sound.hasPiping ? clamp((num(sound.pipeDiameter, 2.5) - 2.5) * 3, -3, 6) : -2;
  const mid =
    sound.resonator === "Chambered" ? -4 : sound.resonator === "Helmholtz" ? -2.5 : sound.resonator === "None" && sound.hasPiping ? 2 : 0;
  return {
    engineId: id,
    points,
    regions,
    refRpm,
    idleRpm: num(engine.idleRpm, 800),
    redline: num(engine.redline, 7000),
    diesel: spec.isDiesel === true,
    turbos,
    exhaustGain: clamp(exhaustLinear * num(sound.exhaustGain, 1), 0, MAX_EXHAUST_GAIN),
    highCut,
    open: !sound.hasMuffler,
    intakeGain: num(sound.intakeGain, 1) * 10 ** (num(sound.intakeDb, 0) / 20) * 0.35,
    itb: sound.itb === true,
    mechGain: num(sound.mechGain, 1) * (1 + num(sound.valvetrainNoise, 0) * 2 + num(sound.gearWhine, 0)),
    bovKind: sound.bovKind || "None",
    wastegateVented: sound.wastegateVented === true,
    popGain: num(spec.popAudibility, 1) * (!sound.hasMuffler ? 1.6 : clamp(highCut / 4000, 0.3, 1.2)),
    hasHighCam: regions.hc_mid !== undefined,
    lowShelfDb: lowShelf,
    midDb: mid,
  };
}

export function newMix(): Mix {
  const layers = {} as Record<LayerName, Layer>;
  for (const name of LAYERS) layers[name] = { volume: 0, speed: 1 };
  return { layers, exhaustCutoff: 16000, exhaustOpen: true, exhaustGain: 1, lowShelfDb: 0, midDb: 0 };
}

/** Equal-power weights of the RPM loop points for rpm (written into out). */
export function pointWeights(points: Point[], rpm: number, out: number[] = []): number[] {
  out.length = 0;
  const count = points.length;
  for (let i = 0; i < count; i++) out.push(0);
  if (count === 0) return out;
  if (rpm <= points[0].rpm) {
    out[0] = 1;
    return out;
  }
  if (rpm >= points[count - 1].rpm) {
    out[count - 1] = 1;
    return out;
  }
  for (let i = 0; i < count - 1; i++) {
    const a = points[i].rpm;
    const b = points[i + 1].rpm;
    if (rpm >= a && rpm < b) {
      const x = (rpm - a) / Math.max(b - a, 1);
      out[i] = Math.cos((x * Math.PI) / 2);
      out[i + 1] = Math.sin((x * Math.PI) / 2);
      break;
    }
  }
  return out;
}

function speedFor(rpm: number, ref: number | undefined): number {
  return clamp(rpm / Math.max(ref ?? 1, 1), MIN_SPEED, MAX_SPEED);
}

const weights: number[] = [];

/** Fills mix from the telemetry. camHigh: the high-lift cam is active (from "Cam" events). */
export function compute(p: Profile, t: MixTelemetry, state: { camHigh: boolean }, mix: Mix): Mix {
  const layers = mix.layers;
  for (const name of LAYERS) layers[name].volume = 0;
  const rpm = Math.max(0, num(t.rpm, 0));
  const throttle = clamp01(num(t.throttle, 0));
  const load = clamp01(num(t.loadFraction, 0) / 0.8);
  const running = t.running === true;
  const cranking = t.cranking === true;
  const redline = Math.max(p.redline, 1000);
  const rpmShare = clamp01(rpm / redline);
  const refs = p.refRpm;

  // Combustion (exhaust) loops.
  if (running) {
    let limiter = t.limiter === true ? 1 : clamp01((num(t.cutFraction, 0) - 0.15) / 0.35);
    if (!p.regions.limiter) limiter = 0;
    const level = (0.6 + 0.4 * rpmShare) * (1 - 0.75 * limiter);
    const on = Math.sin((load * Math.PI) / 2);
    const off = Math.cos((load * Math.PI) / 2);
    const useHc = state.camHigh && p.hasHighCam;
    pointWeights(p.points, rpm, weights);
    p.points.forEach((point, i) => {
      // Every loop tracks the RPM, so one fading in is already at pitch.
      layers[point.on].speed = speedFor(rpm, refs[point.on]);
      if (point.off) layers[point.off].speed = speedFor(rpm, refs[point.off]);
      if (point.hc) layers[point.hc].speed = speedFor(rpm, refs[point.hc]);
      const w = weights[i];
      if (w > 0) {
        if (!point.off) {
          const layer = layers[point.on];
          layer.volume = w * IDLE_GAIN * level;
          layer.speed = speedFor(rpm, refs[point.on]);
        } else {
          const onName = useHc && point.hc ? point.hc : point.on;
          const onLayer = layers[onName];
          onLayer.volume = w * on * level;
          onLayer.speed = speedFor(rpm, refs[onName]);
          const offLayer = layers[point.off];
          offLayer.volume = w * off * OFF_GAIN * level;
          offLayer.speed = speedFor(rpm, refs[point.off]);
        }
      }
    });
    if (limiter > 0) {
      layers.limiter.volume = limiter * 0.95;
      layers.limiter.speed = speedFor(rpm, refs.limiter);
    }
    // Induction: throttle opening and airflow.
    layers.intake.volume =
      p.intakeGain * (0.12 + 0.88 * throttle) * (0.3 + 0.7 * rpmShare) * (p.itb ? 1.6 : 1) * (p.turbos.length > 0 ? 0.55 : 1);
    layers.intake.speed = speedFor(rpm, refs.intake);
  }

  // Mechanical noise whenever the engine turns.
  if (rpm > 30) {
    layers.mech.volume = Math.min(1.2, 0.18 * p.mechGain * (0.3 + 0.9 * rpmShare)) * clamp01(rpm / 300);
    layers.mech.speed = speedFor(rpm, refs.mech);
  }
  if (cranking) {
    layers.crank.volume = 0.85;
    layers.crank.speed = clamp(rpm > 30 ? rpm / (refs.crank ?? 220) : 1, 0.6, 1.5);
  }

  // Turbocharger(s): whine rises with shaft speed and with load.
  const turbos = t.turbos;
  if (Array.isArray(turbos) && p.turbos.length > 0) {
    let fastest = 0;
    for (let i = 0; i < Math.min(2, p.turbos.length); i++) {
      const s = clamp01(num(turbos[i], 0));
      fastest = Math.max(fastest, s);
      const layer = layers[i === 0 ? "turbo1" : "turbo2"];
      layer.volume = p.turbos[i] * s * s * (0.3 + 0.7 * load) * 0.8;
      layer.speed = 0.35 + 1.15 * s;
    }
    layers.hiss.volume = fastest * (0.15 + 0.85 * throttle) * 0.35;
    layers.hiss.speed = 0.7 + 0.6 * fastest;
    layers.surge.volume = clamp01(num(t.surge, 0) * 1.4) * 0.9;
    layers.surge.speed = 0.85 + 0.3 * fastest;
    const boost = Math.max(0, num(t.map, 101.325) - 101.325);
    const gate = clamp01(num(t.wastegate, 0));
    layers.wastegate.volume = gate * clamp01(boost / 80) * (p.wastegateVented ? 0.9 : 0.18);
    layers.wastegate.speed = 0.8 + 0.4 * gate;
  }

  // Cooling: radiator fan and boiling coolant.
  const fan = clamp01(num(t.fan, 0));
  layers.fan.volume = fan * 0.3;
  layers.fan.speed = 0.8 + 0.2 * fan;
  layers.boil.volume = clamp01((num(t.coolant, 80) - 110) / 15) * 0.5;
  layers.boil.speed = 1;

  // Exhaust bus: the muffler low-pass opens up with flow; no muffler = open.
  mix.exhaustOpen = p.open || p.highCut >= 15000;
  mix.exhaustCutoff = clamp(p.highCut * (1 + 0.5 * load + 0.3 * rpmShare), 300, 20000);
  mix.exhaustGain = p.exhaustGain;
  mix.lowShelfDb = p.lowShelfDb;
  mix.midDb = p.midDb;
  return mix;
}

export interface EventSound {
  region?: string;
  volume: number;
  bus: Bus;
}

/** One-shot for a discrete engine event (region undefined = no sound). random: [0, 1). */
export function eventSound(p: Profile, event: { t?: unknown; i?: unknown; kind?: unknown }, random: () => number, lookup: Lookup): EventSound {
  const kind = event.t;
  const i = clamp(num(event.i, 0.6), 0, 1.5);
  switch (kind) {
    case "Pop":
      return { region: "pop_" + (1 + Math.min(3, Math.floor(random() * 4))), volume: Math.min(1.2, i * p.popGain * 0.8), bus: "exhaust" };
    case "Bang":
      return { region: "bang_" + (1 + Math.min(1, Math.floor(random() * 2))), volume: Math.min(1.4, (0.6 + 0.6 * i) * p.popGain), bus: "exhaust" };
    case "Bov": {
      const bov = typeof event.kind === "string" ? event.kind : p.bovKind;
      // No valve: the compressor surges instead.
      if (!bov || bov === "None") return { region: undefined, volume: 0, bus: "bov" };
      let key = "bov_" + bov;
      if (!lookup(key)) key = "bov_Vented";
      return { region: key, volume: clamp(0.35 + 0.5 * i, 0, 1.2), bus: "bov" };
    }
    case "Knock":
      return { region: "knock", volume: clamp(0.3 + i, 0, 1), bus: "block" };
    case "Failure":
      return { region: "failure", volume: 1.1, bus: "block" };
    case "Crank":
      return { region: "solenoid", volume: 0.7, bus: "block" };
    case "Glow":
      return { region: "relay", volume: 0.5, bus: "block" };
    case "Stop":
    case "Stall":
      return { region: "shutdown", volume: 0.6, bus: "block" };
    case "Cam":
      return { region: "cam_switch", volume: 0.35, bus: "block" };
    default:
      return { region: undefined, volume: 0, bus: "block" };
  }
}

/** Regions a profile refers to that the banks do not have. */
export function missingRegions(p: Profile, lookup: Lookup): string[] {
  const missing: string[] = [];
  for (const [layer, key] of Object.entries(p.regions)) if (key && !lookup(key)) missing.push(`${layer}=${key}`);
  return missing;
}

/** Render groups a profile needs (engine loops by variant, plus the shared effects). */
export function groupsFor(p: Profile, lookup: Lookup): string[] {
  const groups = new Set<string>(["fx"]);
  for (const key of Object.values(p.regions)) {
    const info = key ? lookup(key) : undefined;
    if (info) groups.add(info.group);
  }
  return [...groups];
}

// ---------------------------------------------------------------------------
// Controller helpers
// ---------------------------------------------------------------------------

export { VOLUME_KEYS, type VolumeKey };

/** Slider values sanitised to 0..1 (missing: full volume, master 0.8). */
export function volumes(source: unknown): Record<VolumeKey, number> {
  const out = {} as Record<VolumeKey, number>;
  const s = source && typeof source === "object" ? (source as Record<string, unknown>) : {};
  for (const key of VOLUME_KEYS) {
    const v = s[key];
    out[key] = clamp(typeof v === "number" && !Number.isNaN(v) ? v : key === "master" ? 0.8 : 1, 0, 1);
  }
  return out;
}

/** Perceptual slider curve: a slider at half sounds about half as loud. */
export function sliderGain(v: number): number {
  const c = clamp(Number.isFinite(v) ? v : 0, 0, 1);
  return c * c;
}

const TOOL_SOUNDS: Record<string, { regions: string[]; volume: number; speed: number }> = {
  lift: { regions: ["lift"], volume: 0.45, speed: 1 },
  place: { regions: ["place"], volume: 0.7, speed: 1 },
  ratchet: { regions: ["ratchet_1", "ratchet_2"], volume: 0.5, speed: 1 },
  torque: { regions: ["torque"], volume: 0.7, speed: 1 },
  loosen: { regions: ["torque"], volume: 0.6, speed: 0.82 }, // breaking a bolt loose
  seat: { regions: ["seat"], volume: 0.75, speed: 1 },
  remove: { regions: ["remove"], volume: 0.6, speed: 1 },
};

/** Sound for an install animation beat. */
export function toolSound(kind: string, random: () => number): { region?: string; volume: number; speed: number } {
  const sound = Object.prototype.hasOwnProperty.call(TOOL_SOUNDS, kind) ? TOOL_SOUNDS[kind] : undefined;
  if (!sound) return { region: undefined, volume: 0, speed: 1 };
  const index = clamp(Math.floor(random() * sound.regions.length), 0, sound.regions.length - 1);
  return { region: sound.regions[index], volume: sound.volume, speed: sound.speed * (0.95 + 0.1 * random()) };
}
