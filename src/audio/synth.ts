// The game's sound synthesiser (a port of the original offline generator).
// Every sound is original and generated here from simple physical models;
// there are no recordings, samples or third-party sound libraries.
//
// Engine sounds are built per engine from its firing angles, banks, RPM range
// and voicing:
//   * exhaust blowdown pulses at each cylinder's firing, with per-cylinder
//     level and timing variation (header lengths, unequal-length boxer
//     headers, V-engine banks), plus the exhaust-stroke pumping flow,
//   * a pipe resonance (feedback comb) and header/collector formants,
//   * flow noise bursts synchronised to the pulses (rasp),
//   * diesel combustion clatter, rotary peripheral-port pulses,
//   * separate intake (induction pulses + Helmholtz resonance + throttle
//     hiss), mechanical (valvetrain clicks, chain/gear whine, injector tick)
//     and cranking (starter whine + compression chug) layers,
//   * a rev-limiter loop with the cut rhythm.
//
// Every loop is exactly periodic (whole engine cycles, periodic noise,
// steady-state filtering), so it loops seamlessly. Loops are rendered at a
// reference RPM that playback pitch-shifts from.
//
// Rendering is split into small jobs (one region each). This module needs no
// game data (voices.ts derives each engine's VoiceData), so it can run in a
// worker on its own.

import {
  addKernel,
  biquad,
  blowdown,
  comb,
  fade,
  hanning,
  lfilter,
  normalise,
  normalisePeak,
  periodicChain,
  periodicNoise,
  ring,
  Rng,
  type FilterSpec,
  type Kernel,
} from "./dsp";

export const ENGINE_SR = 32000;
export const FX_SR = 44100;
export const SPEED_OF_SOUND_HOT = 520; // m/s in hot exhaust gas

function pmod(a: number, b: number): number {
  return ((a % b) + b) % b;
}

// ---------------------------------------------------------------------------
// Engine voicing
// ---------------------------------------------------------------------------

interface Voice {
  pipe: number;
  formant: number;
  sharp: number;
  rasp: number;
  bankMs: number;
  ulDeg: number;
  rotary?: boolean;
  diesel?: boolean;
}

/** Per-family voicing: pipe length (m, the drone), header formant (Hz), pulse
 *  sharpness, rasp, bank delay (ms) at the collector, unequal-length offset
 *  (crank degrees). */
export const FAMILY: Record<string, Voice> = {
  I4: { pipe: 3.0, formant: 420, sharp: 1.0, rasp: 0.55, bankMs: 0, ulDeg: 0 },
  BoxerUL: { pipe: 3.4, formant: 300, sharp: 0.85, rasp: 0.45, bankMs: 0.6, ulDeg: 26 },
  BoxerEL: { pipe: 3.4, formant: 330, sharp: 0.9, rasp: 0.5, bankMs: 0.15, ulDeg: 0 },
  R2: { pipe: 2.2, formant: 760, sharp: 1.9, rasp: 1.1, bankMs: 0, ulDeg: 0, rotary: true },
  R3: { pipe: 2.3, formant: 820, sharp: 2.0, rasp: 1.05, bankMs: 0, ulDeg: 0, rotary: true },
  I6: { pipe: 3.2, formant: 480, sharp: 1.05, rasp: 0.5, bankMs: 0, ulDeg: 0 },
  V6: { pipe: 3.3, formant: 400, sharp: 0.9, rasp: 0.45, bankMs: 0.45, ulDeg: 0 },
  V10: { pipe: 3.0, formant: 620, sharp: 1.25, rasp: 0.75, bankMs: 0.35, ulDeg: 0 },
  V12: { pipe: 2.9, formant: 700, sharp: 1.3, rasp: 0.7, bankMs: 0.25, ulDeg: 0 },
  D4: { pipe: 3.4, formant: 260, sharp: 0.75, rasp: 0.25, bankMs: 0, ulDeg: 0, diesel: true },
  D5: { pipe: 3.5, formant: 280, sharp: 0.75, rasp: 0.3, bankMs: 0, ulDeg: 0, diesel: true },
  D6: { pipe: 3.6, formant: 300, sharp: 0.8, rasp: 0.3, bankMs: 0, ulDeg: 0, diesel: true },
  DV6: { pipe: 3.6, formant: 280, sharp: 0.8, rasp: 0.3, bankMs: 0.5, ulDeg: 0, diesel: true },
  DV8: { pipe: 3.8, formant: 240, sharp: 0.85, rasp: 0.35, bankMs: 0.9, ulDeg: 0, diesel: true },
};

/** What the synthesiser needs to know about an engine (from the game data). */
export interface VoiceData {
  id: string;
  fuel: string;
  architecture: string;
  turboConfig: string;
  idleRpm: number;
  redline: number;
  limiter: number;
  valvesPerCylinder: number;
  timingDrive: string;
  family: string;
  tone: number;
  idleLope: number;
  equalLengthFamily?: string;
  highCamFamily?: string;
  /** Crank angle of each cylinder's firing (rad, 4-stroke cycle), with its bank. */
  cylinders: { fire: number; bank: number }[];
  /** Rotor phases (rad). */
  rotors: number[];
}

export type Variant = "EL" | "HC" | undefined;

export class EngineVoice {
  readonly data: VoiceData;
  readonly id: string;
  readonly family: string;
  readonly voice: Voice;
  readonly tone: number;
  readonly idleLope: number;
  readonly diesel: boolean;
  readonly rotary: boolean;
  readonly turbo: boolean;
  readonly variant: Variant;
  readonly cycle: number;
  readonly events: [number, number][];
  readonly count: number;

  constructor(data: VoiceData, variant?: Variant) {
    this.data = data;
    this.id = data.id;
    let family = data.family;
    if (variant === "EL" && data.equalLengthFamily) family = data.equalLengthFamily;
    this.family = family;
    const base = Object.prototype.hasOwnProperty.call(FAMILY, family) ? FAMILY[family] : FAMILY.I4;
    this.voice = { ...base };
    this.tone = data.tone;
    this.idleLope = data.idleLope;
    this.diesel = data.fuel === "Diesel";
    this.rotary = data.architecture === "Rotary";
    this.turbo = data.turboConfig !== "NA";
    this.variant = variant;
    if (this.rotary) {
      this.cycle = 2 * Math.PI;
      this.events = data.rotors.map((p) => [pmod(p, 2 * Math.PI), 1]);
    } else {
      this.cycle = 4 * Math.PI;
      this.events = data.cylinders.map((c) => [pmod(c.fire, 4 * Math.PI), c.bank]);
    }
    this.count = this.events.length;
    // Small fixed per-engine spread so engines sharing a family differ.
    const spread = new Rng(this.id, "voice");
    const v = this.voice;
    v.formant *= spread.uniform(0.92, 1.08);
    v.pipe *= spread.uniform(0.93, 1.07);
    // Tone shifts the voicing: higher = smaller, brighter pipes.
    const t = this.tone;
    v.pipe *= 1 - 0.06 * t;
    v.formant *= 1 + 0.12 * t;
    v.sharp *= 1 + 0.08 * t;
    v.rasp = Math.max(0.1, v.rasp * (1 + 0.15 * t));
    if (variant === "HC") {
      v.rasp *= 1.35;
      v.sharp *= 1.15;
      v.formant *= 1.1;
    }
    if (this.turbo) {
      // The turbine wheel breaks up the pulses.
      v.sharp *= 0.8;
      v.rasp *= 0.75;
    }
  }

  cycleTime(rpm: number): number {
    return ((this.cycle / (2 * Math.PI)) * 60) / rpm;
  }
}

/** Whole cycles close to `seconds`: [cycles, samples, exact rpm]. */
export function loopFrames(eng: EngineVoice, rpm: number, seconds: number, sr: number): [number, number, number] {
  const tc = eng.cycleTime(rpm);
  const cycles = Math.max(1, Math.round(seconds / tc));
  const n = Math.round(cycles * tc * sr);
  const exact = ((eng.cycle / (2 * Math.PI)) * 60 * cycles * sr) / n;
  return [cycles, n, exact];
}

interface Firing {
  t: number;
  index: number;
  bank: number;
  amp: number;
}

/** Every firing in the loop with its time, cylinder, bank and strength. */
function firingTimes(eng: EngineVoice, rpm: number, cycles: number, rng: Rng, load: number, lope: number, ulDeg: number): Firing[] {
  const tc = eng.cycleTime(rpm);
  const radToS = tc / eng.cycle;
  const out: Firing[] = [];
  // Fixed per-cylinder character (header length, compression spread).
  const perAmp: number[] = [];
  const perDt: number[] = [];
  for (let i = 0; i < eng.count; i++) perAmp.push(1 + rng.normal(0, 0.06));
  for (let i = 0; i < eng.count; i++) perDt.push(rng.normal(0, 0.00012));
  const total = cycles * tc;
  for (let k = 0; k < cycles; k++) {
    eng.events.forEach(([angle, bank], i) => {
      let a = angle;
      if (ulDeg && bank === 2) a += (ulDeg * Math.PI) / 180;
      const t = k * tc + a * radToS + perDt[i];
      const jitter = rng.normal(0, 0.035 + lope);
      let amp = perAmp[i] * Math.max(0.15, 1 + jitter);
      // Light load: irregular combustion (lean, high residuals).
      if (load < 0.3 && rng.random() < (0.3 - load) * 0.25 * (1 + lope * 4)) amp *= rng.uniform(0.2, 0.6);
      out.push({ t: pmod(t, total), index: i, bank, amp });
    });
  }
  return out;
}

function absLowpassEnvelope(x: Float64Array, cutoff: number, sr: number): Float64Array {
  const abs = new Float64Array(x.length);
  for (let i = 0; i < x.length; i++) abs[i] = Math.abs(x[i]);
  return periodicChain(abs, [biquad("lp", cutoff, 0.7, sr)]);
}

/** Raw exhaust (before the muffler) for one operating point. */
export function renderExhaust(
  eng: EngineVoice,
  rpm: number,
  load: number,
  seconds: number,
  sr: number,
  key: string,
  cut?: (t: number) => boolean,
): [Float64Array, number] {
  const rng = new Rng(eng.id, eng.variant ?? "None", key);
  const [cycles, n, exact] = loopFrames(eng, rpm, seconds, sr);
  const v = eng.voice;
  const lope = eng.idleLope * (rpm < 1.5 * eng.data.idleRpm ? 1 : 0.25);
  const events = firingTimes(eng, exact, cycles, rng, load, lope, v.ulDeg);
  const pulses = new Float64Array(n);
  const flow = new Float64Array(n);
  // Pulse shape: rise/decay shorten with load and sharpness.
  const sharp = v.sharp * (0.7 + 0.6 * load);
  const rise = 0.00045 / sharp;
  const decay = 0.0016 / sharp + 0.0025 * (1 - load);
  let strokeS = (Math.PI / (2 * Math.PI)) * (60 / exact); // 180 crank degrees
  if (eng.rotary) strokeS = ((1.5 * Math.PI) / (2 * Math.PI)) * (60 / exact);
  const bankDelay = v.bankMs / 1000;
  const ampScale = 0.25 + 0.75 * load;
  const pulse = blowdown(rise, decay);
  const hump: Kernel = (tau) => Math.sin(Math.PI * Math.min(1, Math.max(0, tau / strokeS)));
  for (const e of events) {
    const t2 = e.t + (e.bank === 2 ? bankDelay : 0);
    let a = e.amp * ampScale;
    // Cut cycle: no combustion; a weak pumping pulse only.
    if (cut && cut(t2)) a *= 0.08;
    addKernel(pulses, t2, a, pulse, 0.03, sr);
    // Exhaust-stroke pumping (smooth hump).
    addKernel(flow, t2, a * 0.35, hump, strokeS, sr);
  }
  // Rasp: noise bursts gated by the pulse envelope.
  const env = absLowpassEnvelope(pulses, 400, sr);
  const noise = periodicNoise(n, rng, 500, Math.min(9000, sr * 0.45), sr, -4.5);
  const raspGain = v.rasp * (0.4 + 0.8 * load) * 0.9;
  let x: Float64Array = new Float64Array(n);
  for (let i = 0; i < n; i++) x[i] = pulses[i] + flow[i] * 0.6 + noise[i] * Math.max(env[i], 0) * raspGain;
  if (eng.rotary) {
    // Peripheral ports open abruptly and stay open for 270 degrees of the
    // shaft: buzzy, square-ish pulses rich in odd harmonics.
    for (let i = 0; i < n; i++) x[i] = Math.tanh(x[i] * 4) * 0.9 + x[i] * 0.2;
  }
  if (eng.diesel) {
    // Combustion clatter in the exhaust note (strongest at low load).
    const clat = new Float64Array(n);
    const tc = eng.cycleTime(exact);
    for (const e of events) {
      const t0 = pmod(e.t - (130 / 720) * tc, n / sr); // combustion happens before blowdown
      addKernel(clat, t0, e.amp, ring(2600 + 400 * rng.random(), 0.0007), 0.006, sr);
    }
    const clatNoise = periodicNoise(n, rng, 1500, 6000, sr);
    const clatEnv = absLowpassEnvelope(clat, 300, sr);
    const g = (0.55 - 0.35 * load) * 0.6;
    for (let i = 0; i < n; i++) x[i] += (clat[i] + clatNoise[i] * clatEnv[i] * 0.5) * g;
  }
  // Exhaust system: pipe resonance and formants.
  const pipeDelay = (2 * v.pipe) / SPEED_OF_SOUND_HOT;
  const filters: FilterSpec[] = [
    comb(pipeDelay, 0.55, 0.35, sr),
    biquad("peak", v.formant, 1.4, sr, 6),
    biquad("peak", v.formant * 2.6, 2.0, sr, 3 + 3 * load),
    biquad("peak", 90 + 20 * eng.tone, 0.9, sr, 4),
    biquad("hp", 28, 0.7, sr),
    // Pipe walls and gas damping: highs roll off even with no muffler.
    biquad("lp", 2600 + 700 * eng.tone + 1200 * v.rasp, 0.55, sr),
  ];
  if (eng.turbo) filters.push(biquad("lp", 5200, 0.6, sr));
  x = periodicChain(x, filters, 6);
  return [x, exact];
}

export function renderIntake(eng: EngineVoice, rpm: number, seconds: number, sr: number, key: string): [Float64Array, number] {
  const rng = new Rng(eng.id, eng.variant ?? "None", key, "intake");
  const [cycles, n, exact] = loopFrames(eng, rpm, seconds, sr);
  const events = firingTimes(eng, exact, cycles, rng, 1, 0, 0);
  const tc = eng.cycleTime(exact);
  const pulses = new Float64Array(n);
  const kernel = blowdown(0.0012, 0.004);
  // Intake valve opens ~360 degrees after firing (half a 4-stroke cycle).
  for (const e of events) addKernel(pulses, pmod(e.t + 0.5 * tc, n / sr), e.amp, kernel, 0.04, sr);
  const hiss = periodicNoise(n, rng, 900, Math.min(9000, sr * 0.45), sr, -1);
  const env = absLowpassEnvelope(pulses, 200, sr);
  const x = new Float64Array(n);
  for (let i = 0; i < n; i++) x[i] = pulses[i] + hiss[i] * (0.25 + env[i] * 2) * 0.6;
  const helm = 140 + 30 * eng.tone + (eng.rotary ? 60 : 0);
  const y = periodicChain(x, [biquad("peak", helm, 2.5, sr, 9), biquad("peak", helm * 3.1, 3.0, sr, 4), biquad("hp", 50, 0.7, sr)]);
  return [y, exact];
}

const TIMING_TEETH: Record<string, number> = { Chain: 21, Belt: 24, Gear: 34 };
const TIMING_AMP: Record<string, number> = { Chain: 0.1, Belt: 0.04, Gear: 0.18 };

export function renderMech(eng: EngineVoice, rpm: number, seconds: number, sr: number, key: string): [Float64Array, number] {
  const rng = new Rng(eng.id, eng.variant ?? "None", key, "mech");
  const [cycles, n, exact] = loopFrames(eng, rpm, seconds, sr);
  const tc = eng.cycleTime(exact);
  let x: Float64Array = new Float64Array(n);
  const revHz = exact / 60;
  const period = n / sr;
  if (eng.rotary) {
    // No valvetrain: eccentric shaft gear and oil pump whine, apex chatter.
    const chatter = periodicNoise(n, rng, 2500, 9000, sr);
    for (let i = 0; i < n; i++) x[i] = Math.sin(2 * Math.PI * revHz * 3 * 12 * (i / sr)) * 0.15 + chatter[i] * 0.12;
  } else {
    const valves = Math.max(2, Math.floor(eng.data.valvesPerCylinder || 2));
    for (const e of firingTimes(eng, exact, cycles, rng, 1, 0, 0)) {
      for (let v = 0; v < valves; v++) {
        // Exhaust opens ~140 degrees after firing, intake ~340 degrees.
        const offset = ((v % 2 === 0 ? 140 : 340) / 720) * tc + rng.normal(0, 0.0002);
        const f = rng.uniform(3200, 6200);
        addKernel(x, pmod(e.t + offset, period), 0.35 * rng.uniform(0.6, 1), ring(f, 0.0006), 0.004, sr);
        // Valve closing (seat) a little later, softer.
        addKernel(x, pmod(e.t + offset + 0.35 * tc, period), 0.2, ring(f * 0.8, 0.0005), 0.004, sr);
      }
    }
    const drive = eng.data.timingDrive || "Chain";
    const teeth = TIMING_TEETH[drive] ?? 21;
    const mesh = revHz * teeth;
    const amp = TIMING_AMP[drive] ?? 0.1;
    for (let i = 0; i < n; i++) {
      const t = i / sr;
      x[i] += amp * (Math.sin(2 * Math.PI * mesh * t) + 0.4 * Math.sin(2 * Math.PI * 2 * mesh * t));
    }
    if (eng.diesel) {
      // Injector tick and the high-pressure pump.
      for (const e of firingTimes(eng, exact, cycles, rng, 1, 0, 0)) {
        addKernel(x, pmod(e.t - 0.01 * tc, period), 0.9, ring(rng.uniform(1800, 2600), 0.0009), 0.006, sr);
      }
      for (let i = 0; i < n; i++) x[i] += 0.06 * Math.sin(2 * Math.PI * revHz * 1.5 * 3 * (i / sr));
    }
  }
  // Block radiation: band-limited, bright.
  x = periodicChain(x, [biquad("hp", 300, 0.7, sr), biquad("peak", 2400, 1.0, sr, 4)]);
  return [x, exact];
}

/** Starter motor turning the engine over against compression. */
export function renderCrank(eng: EngineVoice, seconds: number, sr: number): [Float64Array, number] {
  const crankRpm = eng.rotary ? 260 : eng.diesel ? 170 : 220;
  const rng = new Rng(eng.id, "crank");
  const [cycles, n, exact] = loopFrames(eng, crankRpm, seconds, sr);
  const tc = eng.cycleTime(exact);
  const period = n / sr;
  // Compression load: the starter slows at each compression stroke.
  const load = new Float64Array(n);
  const w = 0.2 * tc;
  const bump: Kernel = (tau) => Math.exp(-((tau - w) ** 2) / (2 * (w / 2.5) ** 2));
  for (const e of firingTimes(eng, exact, cycles, rng, 1, 0, 0)) addKernel(load, pmod(e.t - 0.04 * tc, period), 1, bump, 0.4 * tc, sr);
  let max = 1e-9;
  for (let i = 0; i < n; i++) max = Math.max(max, load[i]);
  const depth = eng.diesel ? 0.55 : 0.35;
  const speed = new Float64Array(n);
  for (let i = 0; i < n; i++) speed[i] = 1 - (depth * load[i]) / max;
  // Starter: ~2600 rpm motor, 11-tooth pinion: mesh tone + motor hum.
  const phase = new Float64Array(n);
  let acc = 0;
  for (let i = 0; i < n; i++) {
    acc += (2600 / 60) * speed[i];
    phase[i] = (2 * Math.PI * acc) / sr;
  }
  // Keep the phase periodic: round the mean frequency to whole cycles.
  const total = phase[n - 1];
  const fix = (Math.round(total / (2 * Math.PI)) * 2 * Math.PI) / total;
  const buzz = periodicNoise(n, rng, 2000, 7000, sr);
  const chug = new Float64Array(n);
  const chugKernel = blowdown(0.004, 0.02);
  for (const e of firingTimes(eng, exact, cycles, rng, 1, 0, 0)) addKernel(chug, pmod(e.t, period), 1, chugKernel, 0.12, sr);
  const x = new Float64Array(n);
  const chugGain = eng.diesel ? 1.4 : 0.9;
  for (let i = 0; i < n; i++) {
    const p = phase[i] * fix;
    const whine = 0.5 * Math.sin(11 * p) + 0.25 * Math.sin(22 * p) + 0.35 * Math.sin(p * 2);
    x[i] = whine * (0.6 + 0.4 * speed[i]) + buzz[i] * 0.08 + chug[i] * chugGain;
  }
  const y = periodicChain(x, [biquad("hp", 60, 0.7, sr), biquad("peak", 180, 1.0, sr, 5)]);
  return [y, exact];
}

// ---------------------------------------------------------------------------
// Effects (loops)
// ---------------------------------------------------------------------------

function sine(n: number, sr: number, f: number, phase = 0): Float64Array {
  const out = new Float64Array(n);
  for (let i = 0; i < n; i++) out[i] = Math.sin(2 * Math.PI * f * (i / sr) + phase);
  return out;
}

function fxTurboWhistle(sr: number): Float64Array {
  const n = Math.floor(1.0 * sr);
  const rng = new Rng("turbo_whistle");
  // Blade-pass whine at 3 kHz (reference) with harmonics and slow wobble,
  // every partial a whole number of cycles per loop.
  const x = new Float64Array(n);
  for (const [h, a] of [
    [1, 1.0],
    [2, 0.35],
    [3, 0.12],
  ]) {
    const s = sine(n, sr, Math.round(3000 * h), rng.uniform(0, 6.28));
    for (let i = 0; i < n; i++) x[i] += a * s[i];
  }
  const air = periodicNoise(n, rng, 1500, 12000, sr, -1);
  for (let i = 0; i < n; i++) {
    const wob = 1 + 0.08 * Math.sin(2 * Math.PI * 3 * (i / sr));
    x[i] = x[i] * wob * 0.6 + air[i] * 0.35;
  }
  return x;
}

function fxSpoolHiss(sr: number): Float64Array {
  const n = Math.floor(1.2 * sr);
  const x = periodicNoise(n, new Rng("spool_hiss"), 400, 9000, sr, -2);
  return periodicChain(x, [biquad("peak", 2200, 1.2, sr, 5)]);
}

/** Compressor surge flutter: "chu-chu-chu" at 18 Hz (18 whole cycles). */
function fxSurge(sr: number): Float64Array {
  const n = sr;
  const noise = periodicNoise(n, new Rng("surge"), 300, 5000, sr, -2);
  const x = new Float64Array(n);
  for (let i = 0; i < n; i++) {
    const s = Math.sin(2 * Math.PI * 18 * (i / sr));
    x[i] = noise[i] * Math.max(0, s) ** 3 + 0.3 * s;
  }
  return periodicChain(x, [biquad("peak", 900, 1.5, sr, 6)]);
}

function fxWastegate(sr: number): Float64Array {
  const n = Math.floor(1.0 * sr);
  const x = periodicNoise(n, new Rng("wastegate"), 120, 7000, sr, -3);
  for (let i = 0; i < n; i++) x[i] *= 1 + 0.25 * Math.sin(2 * Math.PI * 31 * (i / sr));
  return periodicChain(x, [biquad("peak", 600, 0.9, sr, 6), biquad("peak", 2800, 2, sr, 3)]);
}

function fxFan(sr: number): Float64Array {
  const n = Math.floor(1.0 * sr);
  const air = periodicNoise(n, new Rng("fan"), 200, 6000, sr, -3);
  const x = new Float64Array(n);
  for (let i = 0; i < n; i++) {
    const t = i / sr;
    x[i] = 0.4 * Math.sin(2 * Math.PI * 140 * t) + 0.2 * Math.sin(2 * Math.PI * 280 * t) + air[i];
  }
  return x;
}

function fxBoil(sr: number): Float64Array {
  const n = Math.floor(1.2 * sr);
  const rng = new Rng("boil");
  const hiss = periodicNoise(n, rng, 2000, 12000, sr, -1);
  const bubbles = new Float64Array(n);
  for (let k = 0; k < 40; k++) {
    const t = rng.uniform(0, n / sr);
    const a = rng.uniform(0.3, 1);
    addKernel(bubbles, t, a, ring(rng.uniform(300, 900), 0.01), 0.05, sr);
  }
  const x = new Float64Array(n);
  for (let i = 0; i < n; i++) x[i] = hiss[i] * 0.6 + bubbles[i];
  return x;
}

// ---------------------------------------------------------------------------
// Effects (one-shots)
// ---------------------------------------------------------------------------

const BOV_DUR: Record<string, number> = { Vented: 0.75, Hybrid: 0.6, Race: 0.85, Recirculating: 0.45 };
const BOV_BAND: Record<string, [number, number]> = {
  Vented: [1500, 12000],
  Hybrid: [900, 8000],
  Race: [1800, 14000],
  Recirculating: [300, 2500],
};

function oneshotBov(sr: number, kind: string): Float64Array {
  const rng = new Rng("bov", kind);
  const dur = BOV_DUR[kind];
  const n = Math.floor(dur * sr);
  const attack = kind !== "Recirculating" ? 0.004 : 0.02;
  const noise = rng.normals(n);
  const [lo, hi] = BOV_BAND[kind];
  // Second-order Butterworth band: a high-pass and a low-pass at the band edges.
  const band = lfilter(noise, [biquad("hp", lo, Math.SQRT1_2, sr), biquad("lp", Math.min(hi, sr * 0.45), Math.SQRT1_2, sr)]);
  const hybrid = kind === "Hybrid" ? lfilter(noise, [biquad("bp", 700, 2, sr)]) : undefined;
  const x = new Float64Array(n);
  const t1 = dur * 0.25;
  for (let i = 0; i < n; i++) {
    const t = i / sr;
    const env = Math.min(1, t / attack) * Math.exp(-t / (dur * 0.35));
    x[i] = band[i] * env;
    if (kind === "Race") {
      // Linear chirp 5.2 -> 2.6 kHz (a whistle as the valve slams open).
      const phase = 2 * Math.PI * (5200 * t + (0.5 * (2600 - 5200) * t * t) / t1);
      x[i] += Math.cos(phase) * Math.exp(-t / 0.05) * 0.5;
    }
    if (hybrid) x[i] += hybrid[i] * env * 0.6;
  }
  return fade(x, sr, 0.0005, 0.05);
}

function oneshotPop(sr: number, i: number): Float64Array {
  const rng = new Rng("pop", i);
  const dur = 0.18;
  const n = Math.floor(dur * sr);
  const x = new Float64Array(n);
  addKernel(x, 0.002, 1.0, blowdown(0.0002 + 0.0001 * i, 0.002), 0.02, sr);
  const crack = rng.normals(n);
  for (let k = 0; k < n; k++) x[k] += crack[k] * Math.exp(-k / sr / (0.004 + 0.002 * i)) * 0.6;
  const y = lfilter(x, [comb((2 * (1.4 + 0.4 * i)) / SPEED_OF_SOUND_HOT, 0.6, 0.4, sr), biquad("peak", 700 + 250 * i, 1.2, sr, 5)]);
  return fade(y, sr, 0.0002, 0.04);
}

function oneshotBang(sr: number, i: number): Float64Array {
  const rng = new Rng("bang", i);
  const dur = 0.45;
  const n = Math.floor(dur * sr);
  const crack = rng.normals(n);
  const x = new Float64Array(n);
  for (let k = 0; k < n; k++) {
    const t = k / sr;
    const boom = Math.sin(2 * Math.PI * (55 + 15 * i) * t) * Math.exp(-t / 0.08);
    x[k] = boom * 1.2 + crack[k] * Math.exp(-t / 0.012);
  }
  const y = lfilter(x, [comb((2 * 2.2) / SPEED_OF_SOUND_HOT, 0.55, 0.3, sr)]);
  return fade(y, sr, 0.0002, 0.08);
}

/** Metal impact: decaying inharmonic partials plus a contact noise burst. */
function modal(sr: number, key: string, dur: number, partials: [number, number, number][], noiseAmp = 0.3, noiseDecay = 0.004): Float64Array {
  const rng = new Rng("modal", key);
  const n = Math.floor(dur * sr);
  const x = new Float64Array(n);
  for (const [f, a, d] of partials) {
    const phase = rng.uniform(0, 6.28);
    for (let k = 0; k < n; k++) {
      const t = k / sr;
      x[k] += a * Math.sin(2 * Math.PI * f * t + phase) * Math.exp(-t / d);
    }
  }
  const noise = rng.normals(n);
  for (let k = 0; k < n; k++) x[k] += noise[k] * Math.exp(-k / sr / noiseDecay) * noiseAmp;
  return fade(x, sr, 0.0003, 0.02);
}

function oneshotRatchet(sr: number, i: number): Float64Array {
  // A burst of pawl clicks.
  const rng = new Rng("ratchet", i);
  const dur = 0.22;
  const x = new Float64Array(Math.floor(dur * sr));
  const clicks = 5 + i;
  for (let k = 0; k < clicks; k++) {
    const t0 = 0.004 + k * ((dur * 0.8) / clicks) + rng.normal(0, 0.002);
    addKernel(x, t0, rng.uniform(0.6, 1), ring(rng.uniform(3500, 5200), 0.0009), 0.006, sr);
    addKernel(x, t0, 0.4, ring(rng.uniform(1200, 1600), 0.002), 0.01, sr);
  }
  return fade(x, sr, 0.0002, 0.02);
}

function oneshotTorque(sr: number): Float64Array {
  // Click-type torque wrench breaking over: sharp double clack.
  const x = modal(sr, "torque", 0.25, [
    [2300, 1.0, 0.02],
    [4100, 0.6, 0.012],
    [6800, 0.3, 0.008],
  ], 0.8, 0.002);
  const y = modal(sr, "torque2", 0.25, [
    [1900, 0.6, 0.02],
    [3600, 0.4, 0.01],
  ], 0.5, 0.002);
  const shift = Math.floor(0.035 * sr);
  for (let k = shift; k < x.length; k++) x[k] += y[k - shift] * 0.8;
  return x;
}

function oneshotClunk(sr: number, key: string, heavy: number): Float64Array {
  return modal(sr, key, 0.6, [
    [110 * heavy, 1.0, 0.12],
    [190 * heavy, 0.7, 0.09],
    [420 * heavy, 0.4, 0.05],
    [1150 * heavy, 0.3, 0.02],
    [2900, 0.15, 0.01],
  ], 0.5, 0.006);
}

function oneshotLift(sr: number): Float64Array {
  // A light clink and a rustle of the part leaving the bench.
  const x = modal(sr, "lift", 0.35, [
    [1800, 0.6, 0.03],
    [2700, 0.4, 0.02],
    [5200, 0.2, 0.01],
  ], 0.25, 0.01);
  const n = x.length;
  const air = lfilter(new Rng("lift-air").normals(n), [biquad("bp", 900, 0.8, sr)]);
  const w = hanning(n);
  for (let k = 0; k < n; k++) x[k] += air[k] * w[k] * 0.25;
  return x;
}

const UI_LENGTH: Record<string, number> = { click: 0.06, hover: 0.04, toggle: 0.08, purchase: 0.6, error: 0.35, success: 0.55, notify: 0.45 };

function oneshotUi(sr: number, kind: string): Float64Array {
  const n = Math.floor(UI_LENGTH[kind] * sr);
  let x: Float64Array = new Float64Array(n);
  const tone = (f: number, decay: number, amp: number, delay = 0): void => {
    const s = Math.floor(delay * sr);
    for (let k = s; k < n; k++) {
      const t = (k - s) / sr;
      x[k] += amp * Math.sin(2 * Math.PI * f * t) * Math.exp(-t / decay);
    }
  };
  if (kind === "click") {
    tone(1800, 0.006, 1);
    tone(900, 0.01, 0.5);
  } else if (kind === "hover") {
    tone(2600, 0.004, 0.5);
  } else if (kind === "toggle") {
    tone(1200, 0.008, 1);
    tone(1600, 0.008, 1, 0.03);
  } else if (kind === "purchase") {
    [1318.5, 1760.0, 2637.0].forEach((f, k) => tone(f, 0.18, 0.8 - 0.15 * k, k * 0.07));
    const rng = new Rng("coins");
    for (let k = 0; k < 9; k++) {
      const t = rng.uniform(0.02, 0.3);
      const a = rng.uniform(0.1, 0.3);
      addKernel(x, t, a, ring(rng.uniform(4000, 7000), 0.01), 0.05, sr);
    }
  } else if (kind === "error") {
    for (let k = 0; k < n; k++) {
      const t = k / sr;
      x[k] = (Math.sign(Math.sin(2 * Math.PI * 140 * t)) * 0.4 + Math.sin(2 * Math.PI * 210 * t) * 0.5) * Math.exp(-t / 0.15);
    }
    x = lfilter(x, [biquad("lp", 1800, 0.7, sr)]);
  } else if (kind === "success") {
    [880.0, 1108.7, 1318.5].forEach((f, k) => tone(f, 0.2, 1, k * 0.08));
  } else {
    tone(1046.5, 0.15, 1);
    tone(1568, 0.1, 0.5);
  }
  return fade(x, sr, 0.0005, 0.01);
}

// ---------------------------------------------------------------------------
// Banks: catalogue of every region and jobs that render them
// ---------------------------------------------------------------------------

export interface RegionInfo {
  key: string;
  /** Render group (rendered together on demand). */
  group: string;
  loop: boolean;
  sampleRate: number;
  /** Engine speed the loop was rendered at. */
  rpm?: number;
  load?: number;
  /** Reference playback speed of an effect loop. */
  ref?: number;
}

export interface Region extends RegionInfo {
  data: Float32Array;
}

export interface Job {
  info: RegionInfo;
  render: () => Float32Array;
}

/** Operating points per engine: name -> [rpm, load, seconds]. */
export function enginePoints(d: VoiceData): Record<string, [number, number, number]> {
  const idle = d.idleRpm;
  const span = d.redline - idle;
  return {
    idle: [idle, 0.18, 1.6],
    on_low: [idle + span * 0.22, 1.0, 1.0],
    on_mid: [idle + span * 0.55, 1.0, 1.0],
    on_high: [idle + span * 0.9, 1.0, 1.0],
    off_low: [idle + span * 0.22, 0.04, 1.0],
    off_mid: [idle + span * 0.55, 0.04, 1.0],
    off_high: [idle + span * 0.9, 0.04, 1.0],
  };
}

function loopData(x: Float64Array): Float32Array {
  return Float32Array.from(normalise(x));
}

function shotData(x: Float64Array): Float32Array {
  return Float32Array.from(normalisePeak(x, -3));
}

/** Render jobs of one engine: exhaust loops per variant, then limiter, intake, mechanical and starter. */
export function engineJobs(d: VoiceData): Job[] {
  const sr = ENGINE_SR;
  const jobs: Job[] = [];
  const variants: Variant[] = [undefined];
  if (d.equalLengthFamily) variants.push("EL");
  if (d.highCamFamily) variants.push("HC");
  for (const variant of variants) {
    const eng = new EngineVoice(d, variant);
    const prefix = d.id + (variant ? "." + variant : "");
    const group = d.id + ":" + (variant ?? "base");
    for (const [name, [rpm, load, seconds]] of Object.entries(enginePoints(d))) {
      if (variant === "HC" && !name.startsWith("on_")) continue; // the high cam changes the on-load sound only
      const [, , exact] = loopFrames(eng, rpm, seconds, sr);
      jobs.push({
        info: { key: prefix + "." + name, group, loop: true, sampleRate: sr, rpm: exact, load },
        render: () => loopData(renderExhaust(eng, rpm, load, seconds, sr, name)[0]),
      });
    }
  }
  const eng = new EngineVoice(d);
  const group = d.id + ":aux";
  // Rev limiter: the cut rhythm at the limiter (~12 Hz bounce).
  const limRpm = d.limiter;
  const [, n, limExact] = loopFrames(eng, limRpm, 1.0, sr);
  const loopS = n / sr;
  const bounce = loopS / Math.max(1, Math.round(loopS * 12)); // whole bounces per loop
  const cut = (t: number): boolean => pmod(t, bounce) > bounce * 0.55;
  jobs.push({
    info: { key: d.id + ".limiter", group, loop: true, sampleRate: sr, rpm: limExact, load: 1 },
    render: () => loopData(renderExhaust(eng, limRpm, 1.0, 1.0, sr, "limiter", cut)[0]),
  });
  const mid = d.idleRpm + (d.redline - d.idleRpm) * 0.5;
  const midExact = loopFrames(eng, mid, 1.0, sr)[2];
  jobs.push({
    info: { key: d.id + ".intake", group, loop: true, sampleRate: sr, rpm: midExact },
    render: () => loopData(renderIntake(eng, mid, 1.0, sr, "intake")[0]),
  });
  jobs.push({
    info: { key: d.id + ".mech", group, loop: true, sampleRate: sr, rpm: midExact },
    render: () => loopData(renderMech(eng, mid, 1.0, sr, "mech")[0]),
  });
  const crankRpm = eng.rotary ? 260 : eng.diesel ? 170 : 220;
  jobs.push({
    info: { key: d.id + ".crank", group, loop: true, sampleRate: sr, rpm: loopFrames(eng, crankRpm, 1.2, sr)[2] },
    render: () => loopData(renderCrank(eng, 1.2, sr)[0]),
  });
  return jobs;
}

export const BOV_KINDS = ["Recirculating", "Vented", "Hybrid", "Race"];
export const UI_SOUNDS = ["click", "hover", "toggle", "purchase", "error", "success", "notify"];

/** Render jobs of the shared effects (turbo, cooling, pops, tools, interface). */
export function effectJobs(): Job[] {
  const sr = FX_SR;
  const group = "fx";
  const jobs: Job[] = [];
  const loop = (key: string, fn: (sr: number) => Float64Array): void => {
    jobs.push({ info: { key, group, loop: true, sampleRate: sr, ref: 1 }, render: () => loopData(fn(sr)) });
  };
  const shot = (key: string, fn: () => Float64Array): void => {
    jobs.push({ info: { key, group, loop: false, sampleRate: sr }, render: () => shotData(fn()) });
  };
  loop("turbo_whistle", fxTurboWhistle);
  loop("spool_hiss", fxSpoolHiss);
  loop("surge", fxSurge);
  loop("wastegate", fxWastegate);
  loop("fan", fxFan);
  loop("boil", fxBoil);
  for (const kind of BOV_KINDS) shot("bov_" + kind, () => oneshotBov(sr, kind));
  for (let i = 1; i <= 4; i++) shot("pop_" + i, () => oneshotPop(sr, i));
  for (let i = 1; i <= 2; i++) shot("bang_" + i, () => oneshotBang(sr, i));
  shot("knock", () => modal(sr, "knock", 0.3, [
    [6200, 1.0, 0.03],
    [7900, 0.6, 0.02],
    [9400, 0.3, 0.015],
  ], 0.3, 0.002));
  shot("relay", () => modal(sr, "relay", 0.12, [
    [2400, 1.0, 0.006],
    [5100, 0.5, 0.004],
  ], 0.6, 0.002));
  shot("solenoid", () => oneshotClunk(sr, "solenoid", 1.6));
  shot("failure", () => {
    const clunk = oneshotClunk(sr, "failure", 0.7);
    const bang = oneshotBang(sr, 3);
    const out = new Float64Array(Math.max(clunk.length, bang.length));
    for (let k = 0; k < clunk.length; k++) out[k] += clunk[k];
    for (let k = 0; k < bang.length; k++) out[k] += bang[k] * 0.6;
    return out;
  });
  shot("shutdown", () => oneshotClunk(sr, "shutdown", 0.5));
  shot("cam_switch", () => modal(sr, "cam", 0.15, [
    [900, 1.0, 0.02],
    [2700, 0.5, 0.01],
  ], 0.4, 0.003));
  for (let i = 1; i <= 2; i++) shot("ratchet_" + i, () => oneshotRatchet(sr, i));
  shot("torque", () => oneshotTorque(sr));
  shot("place", () => oneshotClunk(sr, "place", 1.0));
  shot("seat", () => oneshotClunk(sr, "seat", 1.3));
  shot("remove", () => oneshotClunk(sr, "remove", 1.15));
  shot("lift", () => oneshotLift(sr));
  for (const kind of UI_SOUNDS) shot("ui_" + kind, () => oneshotUi(sr, kind));
  return jobs;
}

/** Render jobs of one group ("fx", or "<engine>:base|EL|HC|aux" with that engine's voice data). */
export function groupJobs(group: string, voice?: VoiceData): Job[] {
  if (group === "fx") return effectJobs();
  if (!voice || group.split(":")[0] !== voice.id) return [];
  return engineJobs(voice).filter((j) => j.info.group === group);
}
