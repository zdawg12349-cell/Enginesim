// Engine dynamometer controller. Drives an EngineSimulation instance through
// a complete, repeatable test:
//
//   Starting  -> start the engine if needed
//   Warmup    -> hold ~2,500 RPM on light load until coolant/oil are at
//                operating temperature (game-paced: accelerated heat transfer)
//   Stabilize -> wide-open throttle held at the start RPM by the absorber
//                (lets turbo engines build boost like a real step test)
//   Sweep     -> the absorber lets RPM rise at a fixed rate to the limiter;
//                brake torque is binned every 50 RPM
//   Cooldown  -> throttle closed, engine returns to idle
//
// Power is always derived from measured torque (hp = lb-ft x RPM / 5252), so
// the graph, the result screen and the leaderboard can never disagree.

import { clamp, isFiniteNumber } from "../util/math";
import * as Units from "../util/units";
import type { Spec } from "./buildModel";
import type { EngineSimulation, SimInputs } from "./engineSimulation";

export const BIN_RPM = 50;
export const WARMUP_THERMAL_SCALE = 8;
export const MAX_WARMUP_SECONDS = 40;
export const STABILIZE_SECONDS = 2.0;
export const COOLDOWN_SECONDS = 3.0;
export const ABSORBER_MAX_NM = 6000;

export interface Sample {
  rpm: number;
  torque: number;
  hp: number;
  boost: number;
  lambda: number;
  timing: number;
  egt: number;
  knock: number;
}

export type Phase = "Starting" | "Warmup" | "Stabilize" | "Sweep" | "Cooldown" | "Done" | "Aborted";

export interface DynoResult {
  engineId: string;
  peakHp: number;
  peakHpRpm: number;
  peakTorque: number;
  peakTorqueLbft: number;
  peakTorqueRpm: number;
  maxRpm: number;
  samples: Sample[];
  maxBoost: number;
  maxEgt: number;
  minLambda: number;
  maxKnock: number;
  knockSeconds: number;
  duration: number;
  valid: boolean;
  invalidReason?: string;
  naturallyAspirated: boolean;
  stockBlock: boolean;
  diesel: boolean;
  damageTaken: number;
  failure?: string;
}

interface Bin {
  n: number;
  rpm: number;
  torque: number;
  boost: number;
  lambda: number;
  timing: number;
  egt: number;
  knock: number;
  final?: boolean;
}

export interface DynoRun {
  sim: EngineSimulation;
  phase: Phase;
  phaseTime: number;
  elapsed: number;
  startRpm: number;
  endRpm: number;
  rate: number;
  target: number;
  integ: number;
  absorber: number;
  throttle: number;
  bins: Map<number, Bin>;
  samples: Sample[];
  lastBin: number;
  maxBoost: number;
  maxEgt: number;
  minLambda: number;
  maxKnock: number;
  knockSeconds: number;
  healthStart: Record<string, number>;
  result?: DynoResult;
  aborted: boolean;
  abortReason?: string;
  skipWarmup: boolean;
  newSamples: Sample[];
}

/** [startRpm, endRpm, rate (RPM/s)] for a build and rev limit. */
export function sweepPlan(spec: Spec, revLimit: number): [number, number, number] {
  const engine = spec.engine;
  const startRpm = spec.isDiesel ? Math.max(engine.idleRpm + 400, 1200) : Math.max(engine.idleRpm + 1200, 2000);
  const endRpm = revLimit - 120;
  const rate = clamp(engine.redline * 0.065, 220, 620);
  return [startRpm, endRpm, rate];
}

export interface DynoOptions {
  startRpm?: number;
  endRpm?: number;
  rate?: number;
  skipWarmup?: boolean;
}

export function create(sim: EngineSimulation, opts: DynoOptions = {}): DynoRun {
  const [startRpm, endRpm, rate] = sweepPlan(sim.spec, sim.ctl.revLimit);
  return {
    sim,
    phase: "Starting",
    phaseTime: 0,
    elapsed: 0,
    startRpm: opts.startRpm ?? startRpm,
    endRpm: opts.endRpm ?? endRpm,
    rate: opts.rate ?? rate,
    target: 0,
    integ: 0,
    absorber: 0,
    throttle: 0,
    bins: new Map(),
    samples: [],
    lastBin: -1,
    maxBoost: -Infinity,
    maxEgt: 0,
    minLambda: Infinity,
    maxKnock: 0,
    knockSeconds: 0,
    healthStart: { ...sim.health },
    aborted: false,
    skipWarmup: opts.skipWarmup === true,
    newSamples: [],
  };
}

function setPhase(run: DynoRun, phase: Phase): void {
  run.phase = phase;
  run.phaseTime = 0;
  run.integ = 0;
}

export function abort(run: DynoRun, reason: string): void {
  if (run.phase === "Done" || run.phase === "Aborted") return;
  run.aborted = true;
  run.abortReason = reason;
  run.sim.thermalScale = 1;
  setPhase(run, "Aborted");
  run.result = buildResult(run);
}

/** Absorber torque needed to make engine speed follow `target`. */
function absorberControl(run: DynoRun, target: number, targetRate: number, dt: number): number {
  const sim = run.sim;
  const s = sim.s;
  const inertia = sim.spec.inertia;
  const err = s.rpm - target;
  run.integ = clamp(run.integ + err * dt * 0.6, -400, ABSORBER_MAX_NM);
  // Feed-forward: whatever the engine produces minus what is needed to
  // accelerate its own inertia at the requested rate.
  const feedForward = s.torque - inertia * targetRate * Units.RPM_TO_RADS;
  const torque = feedForward + err * 0.9 + run.integ;
  return clamp(torque, 0, ABSORBER_MAX_NM);
}

function recordSample(run: DynoRun): void {
  const s = run.sim.s;
  const bin = Math.floor(s.rpm / BIN_RPM + 0.5);
  let entry = run.bins.get(bin);
  if (!entry) {
    entry = { n: 0, rpm: 0, torque: 0, boost: 0, lambda: 0, timing: 0, egt: 0, knock: 0 };
    run.bins.set(bin, entry);
  }
  entry.n += 1;
  entry.rpm += s.rpm;
  entry.torque += s.torque;
  entry.boost += s.boost;
  entry.lambda += s.lambda;
  entry.timing += s.timing;
  entry.egt += s.egt;
  entry.knock += s.knock;
  // Finalise bins the sweep has moved past (live graph feed).
  if (bin > run.lastBin) {
    for (let b = Math.max(run.lastBin, bin - 3); b <= bin - 1; b++) {
      const e = run.bins.get(b);
      if (e && !e.final && e.n > 0) {
        e.final = true;
        const rpm = e.rpm / e.n;
        const torque = e.torque / e.n;
        const sample: Sample = {
          rpm,
          torque,
          hp: Units.hpFromTorque(torque, rpm),
          boost: e.boost / e.n,
          lambda: e.lambda / e.n,
          timing: e.timing / e.n,
          egt: e.egt / e.n,
          knock: e.knock / e.n,
        };
        run.samples.push(sample);
        run.newSamples.push(sample);
      }
    }
    run.lastBin = bin;
  }
  run.maxBoost = Math.max(run.maxBoost, s.boost);
  run.maxEgt = Math.max(run.maxEgt, s.egt);
  if (s.lambda < 50) run.minLambda = Math.min(run.minLambda, s.lambda);
  run.maxKnock = Math.max(run.maxKnock, s.knock);
}

/** Advances the dyno by dt seconds (drives the simulation itself). */
export function update(run: DynoRun, dt: number): void {
  const phase = run.phase;
  if (phase === "Done" || phase === "Aborted") return;
  const sim = run.sim;
  const s = sim.s;
  const spec = sim.spec;
  run.elapsed += dt;
  run.phaseTime += dt;
  const inputs: SimInputs = { throttle: 0, load: 0 };

  if (s.failed) {
    abort(run, s.failure ?? "The engine failed during the run.");
    return;
  }

  if (phase === "Starting") {
    if (s.running) {
      setPhase(run, run.skipWarmup ? "Stabilize" : "Warmup");
    } else if (!s.cranking) {
      if (run.phaseTime > 0.1) {
        const [ok, reason] = sim.start();
        if (!ok && !s.running) {
          abort(run, reason ?? "The engine would not start.");
          return;
        }
      }
    } else if (run.phaseTime > 15) {
      abort(run, "The engine would not start.");
      return;
    }
  } else if (phase === "Warmup") {
    sim.thermalScale = WARMUP_THERMAL_SCALE;
    const hold = Math.min(2500, spec.engine.redline * 0.45);
    // Simple speed governor on the throttle with light absorber load.
    run.throttle = clamp(run.throttle + (hold - s.rpm) * dt * 0.0004, 0.05, 0.6);
    inputs.throttle = run.throttle;
    inputs.load = spec.displacement * 12;
    const warm = s.coolant >= spec.thermostat - 2 && s.oil >= 70;
    if (warm || run.phaseTime > MAX_WARMUP_SECONDS) {
      sim.thermalScale = 1;
      setPhase(run, "Stabilize");
    }
  } else if (phase === "Stabilize") {
    run.target = run.startRpm;
    inputs.throttle = run.phaseTime > 0.3 ? 1 : run.phaseTime / 0.3;
    inputs.load = absorberControl(run, run.startRpm, 0, dt);
    if (run.phaseTime >= STABILIZE_SECONDS && Math.abs(s.rpm - run.startRpm) < 80) {
      setPhase(run, "Sweep");
      run.target = run.startRpm;
    } else if (run.phaseTime > STABILIZE_SECONDS + 6) {
      abort(run, "The engine could not hold the start RPM.");
      return;
    }
  } else if (phase === "Sweep") {
    run.target = Math.min(run.target + run.rate * dt, run.endRpm);
    inputs.throttle = 1;
    inputs.load = absorberControl(run, run.target, run.rate, dt);
    if (s.rpm >= run.startRpm - 30) recordSample(run);
    if (s.knock > 0.15) run.knockSeconds += dt;
    // Finish at the end RPM / limiter, or if the engine cannot accelerate any
    // further even with the absorber unloaded.
    const stalledSweep = run.phaseTime > ((run.endRpm - run.startRpm) / run.rate) * 2.5 + 8;
    if (s.rpm >= run.endRpm - 15 || s.limiter || stalledSweep) setPhase(run, "Cooldown");
    if (!s.running) {
      abort(run, "The engine stopped during the sweep.");
      return;
    }
  } else if (phase === "Cooldown") {
    inputs.throttle = 0;
    inputs.load = 0;
    if (run.phaseTime >= COOLDOWN_SECONDS) {
      setPhase(run, "Done");
      run.result = buildResult(run);
    }
  }
  run.absorber = inputs.load ?? 0;
  sim.update(dt, inputs);
}

export function takeNewSamples(run: DynoRun): Sample[] {
  const list = run.newSamples;
  run.newSamples = [];
  return list;
}

export function buildResult(run: DynoRun): DynoResult {
  const sim = run.sim;
  const spec = sim.spec;
  const samples = run.samples;
  samples.sort((a, b) => a.rpm - b.rpm);
  let peakHp = 0;
  let peakHpRpm = 0;
  let peakTq = 0;
  let peakTqRpm = 0;
  let finite = true;
  for (const sample of samples) {
    if (!(isFiniteNumber(sample.torque) && isFiniteNumber(sample.rpm))) finite = false;
    if (sample.hp > peakHp) {
      peakHp = sample.hp;
      peakHpRpm = sample.rpm;
    }
    if (sample.torque > peakTq) {
      peakTq = sample.torque;
      peakTqRpm = sample.rpm;
    }
  }
  let covered = 0;
  if (samples.length > 1) {
    covered = (samples[samples.length - 1].rpm - samples[0].rpm) / Math.max(1, run.endRpm - run.startRpm);
  }
  let valid = true;
  let reason: string | undefined;
  if (run.aborted) {
    valid = false;
    reason = run.abortReason;
  } else if (!finite) {
    valid = false;
    reason = "Invalid measurement.";
  } else if (covered < 0.8) {
    valid = false;
    reason = "The sweep did not cover enough of the RPM range.";
  } else if (!spec.canStart) {
    valid = false;
    reason = "The build is incomplete.";
  }
  let damage = 0;
  for (const [key, start] of Object.entries(run.healthStart)) {
    damage += Math.max(0, start - (sim.health[key] ?? start));
  }
  return {
    engineId: spec.engineId,
    peakHp,
    peakHpRpm,
    peakTorque: peakTq,
    peakTorqueLbft: Units.lbft(peakTq),
    peakTorqueRpm: peakTqRpm,
    maxRpm: samples.length > 0 ? samples[samples.length - 1].rpm : 0,
    samples,
    maxBoost: run.maxBoost === -Infinity ? 0 : run.maxBoost,
    maxEgt: run.maxEgt,
    minLambda: run.minLambda === Infinity ? 1 : run.minLambda,
    maxKnock: run.maxKnock,
    knockSeconds: run.knockSeconds,
    duration: run.elapsed,
    valid,
    invalidReason: reason,
    naturallyAspirated: !spec.isTurbo,
    stockBlock: spec.stockBlock,
    diesel: spec.isDiesel,
    damageTaken: damage,
    failure: sim.s.failure,
  };
}
