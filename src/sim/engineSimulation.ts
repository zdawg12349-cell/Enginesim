// The single engine model shared by the dyno, sound, animation and tuning.
//
// A mean-value engine model integrated at a fixed sub-step. Per step:
//   1. pedal -> drive-by-wire throttle plate (ECU throttle response)
//   2. air path: filter drop, compressor/intercooler charge node (Turbo),
//      throttle orifice (compressible flow), manifold filling lag
//   3. fuelling: ECU lambda map + trims, injector/pump limits, cuts
//      (limiter, launch/two-step, decel fuel cut, overboost), diesel governor
//      and smoke limit
//   4. combustion: ignition/injection timing vs. MBT and the knock limit,
//      knock control, spark blow-out, indicated work from air or fuel energy
//   5. losses: friction (FMEP), pumping (exhaust vs. manifold pressure),
//      accessories; crankshaft dynamics with starter and external load
//   6. exhaust & turbo: backpressure, turbine power, boost control, shaft
//      speed, surge, blow-off and wastegate behaviour
//   7. thermal: coolant, oil, exhaust gas and charge temperatures; oil pressure
//   8. damage & wear (authoritative instance only), warnings, sound events

import { clamp, expApproach, isFiniteNumber, lerp, smoothstep } from "../util/math";
import * as Units from "../util/units";
import * as Combustion from "./combustion";
import { INJECTOR_DUTY_MAX, ve as volumetricEfficiency, type Spec } from "./buildModel";
import * as Ecu from "./ecu";
import * as Turbo from "./turbo";
import * as Damage from "./damage";

const P_ATM = Units.P_ATM;
const R_AIR = Units.R_AIR;
const CP_AIR = Units.CP_AIR;
const FOUR_PI = 4 * Math.PI;
const TWO_PI = 2 * Math.PI;
const RPM_TO_RADS = Units.RPM_TO_RADS;

// Calibration constants (documented, shared by every engine)
export const SUBSTEP = 1 / 120; // seconds per physics step
export const MAX_STEPS_PER_UPDATE = 40;
// Friction mean effective pressure (kPa) = (C0 + C1*N + C2*N^2) * frictionScale,
// N in thousands of RPM. Pumping work is modelled separately.
export const FMEP_C0 = 75;
export const FMEP_C1 = 8;
export const FMEP_C2 = 1.6;
/** Fraction of fuel energy rejected to the coolant. */
export const HEAT_TO_COOLANT: Record<string, number> = { Gasoline: 0.28, Diesel: 0.24, Rotary: 0.33 };
/** Game-paced warm-up: heat input is multiplied while below thermostat temperature. */
export const WARMUP_ASSIST = 2.5;
/** Starter motor stall torque (Nm per litre^0.85); diesels get 1.5x. */
export const STARTER_TORQUE = 52;
/** Cranking time before the ECU has crank/cam sync and fires (seconds). */
export const SYNC_TIME = { Gasoline: 0.55, Diesel: 0.8 };
/** Throttle plate minimum leakage and idle air bypass size (fractions of full area). */
export const THROTTLE_LEAK = 0.0015;
export const IDLE_BYPASS = 0.05;

/** component -> how strongly damage reduces combustion efficiency */
const HEALTH_EFFECTS: [string, number][] = [
  ["Pistons", 0.12],
  ["HeadGasket", 0.1],
  ["Valvetrain", 0.08],
  ["CylinderHead", 0.06],
];

const SEIZE_COMPONENTS = new Set(["MainBearings", "ConnectingRods", "Crankshaft", "Pistons"]);

export interface SimEvent {
  t: string;
  time?: number;
  i?: number;
  d?: number;
  kind?: string;
  high?: boolean;
  boost?: number;
  vented?: boolean;
  flame?: boolean;
  reason?: string;
  component?: string;
  message?: string;
}

export interface SimState {
  time: number;
  rpm: number;
  omega: number;
  crank: number;
  running: boolean;
  ignition: boolean;
  cranking: boolean;
  starterTimer: number;
  glowTimer: number;
  pedal: number;
  throttle: number;
  idleBypass: number;
  idleInteg: number;
  dieselIdleInteg: number;
  map: number;
  pIc: number;
  pExh: number;
  boost: number;
  load: number;
  chargeTemp: number;
  airflow: number;
  fuelFlow: number;
  lambda: number;
  lambdaTarget: number;
  afr: number;
  timing: number;
  mbt: number;
  knockLimit: number;
  knock: number;
  knockRetard: number;
  torque: number;
  indicatedTorque: number;
  frictionTorque: number;
  pumpingTorque: number;
  power: number;
  hp: number;
  loadFraction: number;
  egt: number;
  coolant: number;
  oil: number;
  oilPressure: number;
  oilRequired: number;
  fan: number;
  ve: number;
  injectorDuty: number;
  fuelLimited: boolean;
  smokeLimited: boolean;
  cutFraction: number;
  fuelCut: number;
  ignitionCut: number;
  misfire: number;
  unburnt: number;
  limiterLatch: boolean;
  limiter: boolean;
  launchLatch: boolean;
  launchActive: boolean;
  dfcoTimer: number;
  dfco: boolean;
  overboostTimer: number;
  antiLag: boolean;
  camHigh: boolean;
  popAccum: number;
  bangAccum: number;
  surgeAccum: number;
  wastegateEdge: boolean;
  bovEdge: boolean;
  knockEdge: boolean;
  failed: boolean;
  failure?: string;
  failedComponent?: string;
  warn: Record<string, number>;
  boostTarget: number;
  turboSpeed: number;
  surge: number;
  externalLoad: number;
  runTime: number;
  a2wHeat: number;
}

function newState(ambient: number): SimState {
  return {
    time: 0,
    rpm: 0,
    omega: 0,
    crank: 0,
    running: false,
    ignition: false,
    cranking: false,
    starterTimer: 0,
    glowTimer: 0,
    pedal: 0,
    throttle: 0,
    idleBypass: 0.3,
    idleInteg: 0,
    dieselIdleInteg: 0,
    map: P_ATM,
    pIc: P_ATM,
    pExh: P_ATM,
    boost: 0,
    load: 1,
    chargeTemp: ambient,
    airflow: 0,
    fuelFlow: 0,
    lambda: 1,
    lambdaTarget: 1,
    afr: 14.7,
    timing: 10,
    mbt: 20,
    knockLimit: 40,
    knock: 0,
    knockRetard: 0,
    torque: 0,
    indicatedTorque: 0,
    frictionTorque: 0,
    pumpingTorque: 0,
    power: 0,
    hp: 0,
    loadFraction: 0,
    egt: ambient,
    coolant: ambient,
    oil: ambient,
    oilPressure: 0,
    oilRequired: 0.6,
    fan: 0,
    ve: 0,
    injectorDuty: 0,
    fuelLimited: false,
    smokeLimited: false,
    cutFraction: 0,
    fuelCut: 0,
    ignitionCut: 0,
    misfire: 0,
    unburnt: 0,
    limiterLatch: false,
    limiter: false,
    launchLatch: false,
    launchActive: false,
    dfcoTimer: 0,
    dfco: false,
    overboostTimer: 0,
    antiLag: false,
    camHigh: false,
    popAccum: 0,
    bangAccum: 0,
    surgeAccum: 0,
    wastegateEdge: false,
    bovEdge: false,
    knockEdge: false,
    failed: false,
    warn: {},
    boostTarget: 0,
    turboSpeed: 0,
    surge: 0,
    externalLoad: 0,
    runTime: 0,
    a2wHeat: 0,
  };
}

export interface SimInputs {
  throttle?: number; // 0..1
  launch?: boolean;
  load?: number; // Nm of external absorber torque, >= 0
  extraInertia?: number; // kg m^2
}

export interface SimOptions {
  ambient?: number;
  authoritative?: boolean;
  health?: unknown;
  wear?: number;
  substep?: number;
}

// Throttle flow function for air (gamma = 1.4).
const CRITICAL_RATIO = 0.528;
const PSI_CHOKED = 0.6847;
export function psi(r: number): number {
  if (r <= CRITICAL_RATIO) return PSI_CHOKED;
  const v = 7 * (r ** 1.4285714 - r ** 1.7142857);
  return v > 0 ? Math.sqrt(v) : 0;
}

/**
 * Equilibrium manifold/upstream pressure ratio for a throttle of effective
 * area `area` (m^2) feeding an engine that swallows `kEng` kg/s per kPa of
 * manifold pressure. Independent of the upstream pressure.
 */
export function throttleRatio(area: number, kEng: number, tempK: number): number {
  if (kEng <= 1e-12) return 1;
  const a = (area * 1000) / Math.sqrt(R_AIR * tempK);
  let lo = 0.005;
  let hi = 1;
  for (let i = 0; i < 22; i++) {
    const mid = (lo + hi) * 0.5;
    if (a * psi(mid) - kEng * mid > 0) lo = mid;
    else hi = mid;
  }
  return (lo + hi) * 0.5;
}

/** Hysteresis limiter. Returns cut fraction and the new latch state. */
function limiterCut(kind: string, rpm: number, limit: number, latch: boolean): [number, boolean] {
  if (kind === "Soft") return [smoothstep(limit - 220, limit + 40, rpm), rpm > limit - 220];
  const band = kind === "IgnitionCut" ? 70 : 160;
  if (rpm >= limit) latch = true;
  else if (rpm < limit - band) latch = false;
  if (!latch) return [0, false];
  // Progressive cylinder cut: the ECU cuts more cylinders the further the
  // engine overshoots, so boost building on a two-step cannot drag the engine
  // past its limit.
  if (kind === "IgnitionCut") return [clamp(0.85 + (rpm - limit) / 400, 0.85, 1), true];
  return [1, true];
}

function setWarning(s: SimState, code: string, active: boolean, hold = 1.5): void {
  if (active) s.warn[code] = hold;
}

export const SNAPSHOT_FIELDS = [
  "rpm",
  "throttle",
  "map",
  "boost",
  "boostTarget",
  "torque",
  "power",
  "lambda",
  "timing",
  "knock",
  "knockRetard",
  "egt",
  "coolant",
  "oil",
  "oilPressure",
  "chargeTemp",
  "turboSpeed",
  "surge",
  "cutFraction",
  "injectorDuty",
  "fan",
  "loadFraction",
] as const;

export type Snapshot = Record<(typeof SNAPSHOT_FIELDS)[number], number> & {
  running: boolean;
  cranking: boolean;
  limiter: boolean;
  launch: boolean;
  failed: boolean;
  turbos?: number[];
  wastegate?: number;
  bov?: number;
};

export class EngineSimulation implements Damage.DamageTarget {
  authoritative: boolean;
  ambient: number;
  health: Damage.Health;
  wear: number;
  damageCause: Record<string, string> = {};
  damageCauseRate: Record<string, number> = {};
  damageRate: Record<string, number> = {};
  events: SimEvent[] = [];
  accumulator = 0;
  time = 0;
  thermalScale = 1;
  substep: number;
  ctx: Damage.DamageContext = {
    rpm: 0,
    specificTorque: 0,
    timingOverMbt: 0,
    knock: 0,
    coolant: 0,
    oilTemp: 0,
    oilPressure: 0,
    oilRequired: 0,
    egt: 0,
    lambda: 1,
    load: 0,
    turboSpeed: 0,
    surge: 0,
    antiLag: false,
    airFiltered: true,
    filtration: 1,
  };
  s: SimState;
  spec!: Spec;
  tune!: Ecu.Tune;
  ctl!: Ecu.Resolved;
  turbo: Turbo.TurboState | undefined;
  vd = 0;
  etaBase = 0;
  idleArea = 0;
  chargeVolume = 0;
  starterTorque = 0;
  oilCoolantUA = 0;
  convectionUA = 0;
  heatToCoolant = 0.28;
  lopeAmp = 0;

  constructor(spec: Spec, tune: Ecu.Tune, opts: SimOptions = {}) {
    const ambient = isFiniteNumber(opts.ambient) ? clamp(opts.ambient, -20, 45) : Units.T_AMBIENT;
    this.authoritative = opts.authoritative === true;
    this.ambient = ambient;
    this.health = Damage.sanitizeHealth(opts.health);
    this.wear = isFiniteNumber(opts.wear) ? clamp(opts.wear, 0, 100) : 0;
    this.substep = opts.substep ?? SUBSTEP;
    this.s = newState(ambient);
    this.setBuild(spec, tune);
  }

  /** Applies a (possibly changed) build. Temperatures and health carry over. */
  setBuild(spec: Spec, tune: Ecu.Tune): void {
    this.spec = spec;
    this.tune = tune;
    this.ctl = Ecu.resolve(spec, tune);
    this.turbo = spec.isTurbo ? Turbo.create(spec, this.ambient) : undefined;
    const disp = spec.displacement;
    this.vd = disp / 1000;
    this.etaBase = Combustion.indicatedEfficiency(spec, spec.compression) * (spec.efficiencyMult ?? 1);
    this.idleArea = spec.throttleAreaMax * IDLE_BYPASS;
    this.chargeVolume = 0.001 * (1.0 + 1.2 * spec.intercooler.volume) * Math.max(1, disp / 2.5);
    this.starterTorque = STARTER_TORQUE * disp ** 0.85 * (spec.isDiesel ? 1.5 : 1);
    this.oilCoolantUA = 450 * disp ** 0.6;
    this.convectionUA = 25 * disp ** 0.6;
    this.heatToCoolant = HEAT_TO_COOLANT[spec.isRotary ? "Rotary" : spec.fuel] ?? 0.28;
    this.lopeAmp = (1 - spec.idleQuality) * 0.25 + spec.sound.idleLope * 0.5;
  }

  /** Live tuning: maps and settings take effect immediately. */
  setTune(tune: Ecu.Tune): void {
    this.tune = tune;
    this.ctl = Ecu.resolve(this.spec, tune);
  }

  setHealth(health: unknown, wear?: number): void {
    this.health = Damage.sanitizeHealth(health);
    if (wear !== undefined && isFiniteNumber(wear)) this.wear = clamp(wear, 0, 100);
  }

  isDamaged(): boolean {
    return Object.values(this.health).some((v) => v < 100);
  }

  /** Restores components to full health and clears a failure (engine stopped). */
  repair(keys?: readonly string[]): void {
    const s = this.s;
    s.rpm = 0;
    s.omega = 0;
    s.running = false;
    s.cranking = false;
    s.ignition = false;
    s.runTime = 0;
    for (const key of keys ?? Damage.COMPONENTS) {
      this.health[key] = 100;
      delete this.damageCause[key];
      delete this.damageCauseRate[key];
    }
    const stillBroken = Object.values(this.health).some((v) => v <= 0);
    if (!stillBroken) {
      s.failed = false;
      s.failure = undefined;
      s.failedComponent = undefined;
    }
  }

  /** Cheap thermal decay for an engine standing still. Returns true if it applied. */
  restCool(dt: number): boolean {
    const s = this.s;
    if (s.running || s.cranking || s.rpm > 1 || !isFiniteNumber(dt) || dt <= 0) return false;
    const ambient = this.ambient;
    const decay = (value: number, tau: number) => ambient + (value - ambient) * Math.exp(-dt / tau);
    s.coolant = decay(s.coolant, 900);
    s.oil = decay(s.oil, 1100);
    s.egt = decay(s.egt, 90);
    s.chargeTemp = decay(s.chargeTemp, 150);
    s.oilPressure = 0;
    s.rpm = 0;
    s.omega = 0;
    s.torque = 0;
    s.map = P_ATM;
    s.boost = 0;
    const ts = this.turbo;
    if (ts) {
      for (const unit of ts.units) {
        unit.speed *= Math.exp(-dt / 6);
        const omega = unit.speed * unit.omegaMax;
        unit.energy = 0.5 * unit.J * omega * omega;
      }
      s.turboSpeed = Turbo.maxSpeed(ts);
    }
    for (const code of Object.keys(s.warn)) {
      const left = s.warn[code] - dt;
      if (left > 0) s.warn[code] = left;
      else delete s.warn[code];
    }
    return true;
  }

  /** Puts the engine at a given temperature (dyno preparation, tests). */
  setTemperatures(coolant: number, oil: number): void {
    this.s.coolant = coolant;
    this.s.oil = oil;
  }

  private pushEvent(event: SimEvent): void {
    if (this.events.length < 96) {
      event.time = this.time;
      this.events.push(event);
    }
  }

  drainEvents(): SimEvent[] {
    const events = this.events;
    this.events = [];
    return events;
  }

  /** Returns [ok, reason]. */
  start(): [boolean, string | undefined] {
    const s = this.s;
    const spec = this.spec;
    if (s.failed) return [false, "The engine is broken: " + (s.failure ?? "repair it first.")];
    if (!spec.canStart) return [false, spec.blockers[0] ?? "The engine is not fully assembled."];
    if (s.running) return [false, "The engine is already running."];
    if (s.cranking) return [false, "Already cranking."];
    s.ignition = true;
    s.cranking = true;
    s.starterTimer = 0;
    if (spec.isDiesel) {
      s.glowTimer = spec.glowPreheat * clamp((50 - s.coolant) / 40, 0.15, 1);
      this.pushEvent({ t: "Glow", d: s.glowTimer });
    } else {
      s.glowTimer = 0;
    }
    this.pushEvent({ t: "Crank" });
    return [true, undefined];
  }

  stop(): void {
    const s = this.s;
    if (s.ignition || s.cranking) {
      s.ignition = false;
      s.cranking = false;
      this.pushEvent({ t: "Stop" });
    }
  }

  update(dt: number, inputs?: SimInputs): void {
    if (!isFiniteNumber(dt) || dt <= 0) return;
    this.accumulator += Math.min(dt, 0.5);
    const h = this.substep;
    let steps = 0;
    while (this.accumulator >= h) {
      this.step(h, inputs);
      this.accumulator -= h;
      steps += 1;
      if (steps >= MAX_STEPS_PER_UPDATE) {
        this.accumulator = 0;
        break;
      }
    }
    // Warning hold timers tick at frame rate.
    const warn = this.s.warn;
    for (const code of Object.keys(warn)) {
      const left = warn[code] - dt;
      if (left <= 0) delete warn[code];
      else warn[code] = left;
    }
  }

  step(dt: number, inputs?: SimInputs): void {
    const spec = this.spec;
    const ctl = this.ctl;
    const s = this.s;
    const engine = spec.engine;
    const diesel = spec.isDiesel;
    const fuel = ctl.fuel;
    const health = this.health;
    const ambient = this.ambient;
    this.time += dt;
    s.time = this.time;

    // 1. Inputs
    const pedal = inputs && isFiniteNumber(inputs.throttle) ? clamp(inputs.throttle, 0, 1) : 0;
    const launchHeld = inputs !== undefined && inputs.launch === true;
    const externalLoad = inputs && isFiniteNumber(inputs.load) ? clamp(inputs.load, 0, 20000) : 0;
    const extraInertia = inputs && isFiniteNumber(inputs.extraInertia) ? clamp(inputs.extraInertia, 0, 50) : 0;
    s.pedal = pedal;
    s.externalLoad = externalLoad;
    s.throttle = expApproach(s.throttle, pedal, lerp(0.12, 0.02, ctl.throttleResponse), dt);

    let rpm = s.rpm;
    const coolant = s.coolant;
    const coldness = clamp((70 - coolant) / 50, 0, 1);
    const idleTarget = ctl.idleRpm + 280 * coldness * (1 - (spec.coldIdle ?? 0) * 0.5);

    // Starter, glow plugs and combustion enable.
    if (s.glowTimer > 0) s.glowTimer -= dt;
    const starterOn = s.cranking && s.glowTimer <= 0;
    const synced = !s.cranking || s.starterTimer >= SYNC_TIME[diesel ? "Diesel" : "Gasoline"];
    const combustionOn =
      s.ignition && !s.failed && synced && rpm >= (diesel ? 160 : 130) && (!diesel || s.glowTimer <= 0);

    // 2. Air path
    const vd = this.vd;
    const nCyc = rpm / 120; // complete 720-degree cycles per second
    const variable = spec.variableCam;
    const ve = volumetricEfficiency(spec, rpm, variable ? ctl.camCrossover : undefined);
    if (variable) {
      const high = rpm >= ctl.camCrossover;
      if (high !== s.camHigh) {
        s.camHigh = high;
        if (s.running) this.pushEvent({ t: "Cam", high });
      }
    }
    const backRatio = s.pExh / Math.max(s.map, 5);
    let veEff = ve * clamp(1.04 - 0.04 * backRatio, 0.75, 1.03);
    // Damaged valvetrain/head leak and breathe badly.
    veEff *= 0.85 + (0.15 * Math.min(health.Valvetrain, health.CylinderHead)) / 100;
    s.ve = veEff;

    // Intake temperature (C). Turbo charge temperature is computed below.
    const tIntake = ambient + spec.iatDelta + 0.06 * Math.max(0, coolant - 60) - fuel.chargeCooling;
    const ts = this.turbo;
    const tChargeC = ts ? s.chargeTemp : tIntake;
    const tChargeK = tChargeC + 273.15;
    const kEng = (veEff * vd * nCyc * 1000) / (R_AIR * tChargeK); // kg/s per kPa of MAP

    const filterQ = s.airflow / spec.airflowRef;
    const filterDrop = spec.filterRestriction * filterQ * filterQ;
    const p1 = P_ATM - filterDrop;

    // Anti-lag: the race ECU keeps the throttle cracked and burns fuel in the
    // exhaust manifold while off-throttle so the turbo keeps spinning.
    const antiLag = ts !== undefined && ctl.antiLag && s.running && pedal < 0.1 && rpm > 2500;
    s.antiLag = antiLag;

    let r: number;
    let throttleArea = 0;
    if (diesel) {
      r = 0.995;
    } else {
      let plate = s.throttle;
      const e = idleTarget - rpm;
      if (pedal < 0.03 && (s.running || s.cranking)) s.idleInteg = clamp(s.idleInteg + e * dt * 0.0006, -0.4, 0.8);
      let bypass = clamp(0.25 + e * 0.0012 + s.idleInteg, 0, 1);
      if (s.cranking) bypass = 0.6;
      if (antiLag) {
        bypass = 1;
        plate = Math.max(plate, 0.12);
      }
      s.idleBypass = bypass;
      throttleArea = spec.throttleAreaMax * (THROTTLE_LEAK + (1 - THROTTLE_LEAK) * plate ** 1.8) + this.idleArea * bypass;
      r = throttleRatio(throttleArea, kEng, tChargeK);
    }

    if (ts) {
      const icDrop = Turbo.IC_DROP_KPA * spec.intercooler.pressureDrop;
      const t1 = tIntake + 273.15;
      let [pEq, compFlow] = Turbo.solveCharge(ts, p1, t1, kEng * r, r, icDrop, spec.airflowRef, spec.bov.capacity);
      // Flow reversal unloads the dead-headed compressor.
      if (ts.surge > 0) pEq = p1 + (pEq - p1) * (1 - 0.35 * ts.surge);
      const rho = (s.pIc * 1000) / (R_AIR * tChargeK);
      const tau = clamp((this.chargeVolume * rho) / Math.max(compFlow, 1e-3), 0.02, 0.5);
      s.pIc = expApproach(s.pIc, pEq, tau, dt);
      // Charge temperature: compressor heating, intercooler, heat soak.
      const t2 = Turbo.outletTemperature(ts, t1) - 273.15;
      const ic = spec.intercooler;
      const eff = ic.effectiveness * (1 - 0.25 * clamp(compFlow / spec.airflowRef - 1, 0, 1));
      const sink = ic.airToWater ? ambient + 12 + 0.1 * (coolant - ambient) : ambient;
      const tIc = t2 - eff * (t2 - sink) + 0.04 * Math.max(0, coolant - 60) - fuel.chargeCooling;
      s.chargeTemp = expApproach(s.chargeTemp, Math.max(tIc, tIntake), 0.5, dt);
      s.a2wHeat = ic.airToWater ? compFlow * CP_AIR * Math.max(0, t2 - tIc) : 0;
    } else {
      s.pIc = p1;
      s.chargeTemp = tIntake;
      s.a2wHeat = 0;
    }

    const mapEq = r * s.pIc;
    const volFlow = veEff * vd * nCyc;
    let tauMap = clamp(spec.plenumVolume / (volFlow + throttleArea * 90 + 1e-4), 0.006, 0.3);
    if (diesel) tauMap = 0.02;
    s.map = expApproach(s.map, mapEq, tauMap, dt);
    const map = s.map;
    const load = map / P_ATM;
    s.load = load;
    s.boost = map - P_ATM;

    const airCycle = (veEff * vd * map * 1000) / (R_AIR * tChargeK); // kg of air per cycle
    const airflow = airCycle * nCyc;
    s.airflow = airflow;

    // 3. Fuelling and cuts
    let fuelCut = 0;
    let ignCut = 0;
    let timingAdjust = 0;
    // Rev limiter
    const [limitCut, latch] = limiterCut(diesel ? "Soft" : ctl.limiterType, rpm, ctl.revLimit, s.limiterLatch);
    s.limiterLatch = latch;
    const wasLimiting = s.limiter;
    s.limiter = limitCut > 0.5;
    if (s.limiter && !wasLimiting) this.pushEvent({ t: "Limiter", kind: ctl.limiterType });
    if (ctl.limiterType === "IgnitionCut" && !diesel) {
      ignCut = Math.max(ignCut, limitCut);
    } else if (ctl.limiterType === "Soft" && !diesel) {
      fuelCut = Math.max(fuelCut, limitCut * 0.9);
      timingAdjust -= 10 * limitCut;
    } else if (!diesel) {
      fuelCut = Math.max(fuelCut, limitCut);
    }

    // Launch control / two-step: a lower limiter while the launch button is held.
    const launchActive = ctl.launchEnabled && launchHeld && s.running;
    s.launchActive = launchActive;
    if (launchActive) {
      const cutKind = ctl.launchCut === "Ignition" ? "IgnitionCut" : "FuelCut";
      const [lc, launchLatch] = limiterCut(cutKind, rpm, ctl.launchRpm, s.launchLatch);
      s.launchLatch = launchLatch;
      if (cutKind === "IgnitionCut" && !diesel) {
        // Two-step: ignition cut plus retard keeps fuel flowing into a hot
        // exhaust (bangs, flames, turbo spool).
        ignCut = Math.max(ignCut, lc);
        if (rpm > ctl.launchRpm - 400) timingAdjust -= ctl.launchRetard;
      } else {
        fuelCut = Math.max(fuelCut, lc);
      }
    } else {
      s.launchLatch = false;
    }

    // Decel fuel cut (with optional "pops & bangs" overrun fuelling instead).
    const overrun = s.running && pedal < 0.02 && rpm > idleTarget + 600;
    if (overrun) s.dfcoTimer += dt;
    else s.dfcoTimer = 0;
    let overrunFuel = false;
    s.dfco = false;
    if (overrun && !diesel) {
      if (ctl.overrunPops > 0) {
        overrunFuel = true;
        timingAdjust -= 18 * ctl.overrunPops;
        ignCut = Math.max(ignCut, 0.3 * ctl.overrunPops);
      } else if (ctl.decelFuelCut && s.dfcoTimer > 0.3) {
        fuelCut = 1;
        s.dfco = true;
      }
    }

    // Overboost protection.
    if (ts) {
      const limit = ctl.overboostLimit ?? s.boostTarget + 35;
      if (ctl.overboostProtection && s.boost > limit && s.overboostTimer <= 0) {
        s.overboostTimer = 0.7;
        this.pushEvent({ t: "Overboost", boost: s.boost });
      }
    }
    if (s.overboostTimer > 0) {
      s.overboostTimer -= dt;
      fuelCut = 1;
      setWarning(s, "Overboost", true, 3);
    }

    if (!combustionOn) fuelCut = 1;

    let fuelCycle: number; // kg per cycle injected
    let lambda: number;
    let injectorDuty: number;
    let fuelLimited = false;
    let smokeLimited = false;
    let lambdaTarget = 1;
    if (diesel) {
      const fullMg = Ecu.lookupRow(ctl, "dieselFuel", rpm) * (spec.injectorMgMax ?? 0);
      const e = idleTarget - rpm;
      if (s.running || s.cranking) {
        if (e > -250) {
          s.dieselIdleInteg = clamp(s.dieselIdleInteg + e * dt * 0.00025, -0.2, 0.4);
        } else {
          // Anti-windup: well above idle the governor is not in control, so
          // the integrator relaxes to neutral instead of winding down.
          s.dieselIdleInteg = expApproach(s.dieselIdleInteg, 0, 0.5, dt);
        }
      }
      const idleFrac = clamp(0.06 + e * 0.0006 + s.dieselIdleInteg, 0, 0.45);
      const demandFrac = s.throttle ** 1.15;
      let fraction = Math.max(demandFrac, idleFrac);
      if (s.cranking) fraction = Math.max(fraction, 0.35);
      let mg = fraction * fullMg * (1 + ctl.fuelTrim / 100);
      // Governor droop at the limiter.
      mg *= clamp((ctl.revLimit + 60 - rpm) / 260, 0, 1);
      fuelCycle = mg * 1e-6 * engine.cylinders;
      const smokeLambda = Ecu.lookupMap(ctl, "afr", rpm, s.throttle) * (1 - ((spec.railBar ?? 1800) - 1800) / 12000);
      lambdaTarget = smokeLambda;
      const maxFuel = airCycle / (fuel.stoich * smokeLambda);
      if (fuelCycle > maxFuel) {
        fuelCycle = maxFuel;
        smokeLimited = demandFrac > 0.3;
      }
      if (fuelCycle * nCyc > spec.pumpKgs) {
        fuelCycle = spec.pumpKgs / Math.max(nCyc, 1e-6);
        fuelLimited = true;
      }
      injectorDuty = mg / (spec.injectorMgMax ?? 1);
      fuelCycle *= 1 - fuelCut;
      lambda = fuelCycle > 1e-9 ? airCycle / (fuel.stoich * fuelCycle) : 99;
    } else {
      const lambdaMap = Ecu.lookupMap(ctl, "afr", rpm, load);
      lambdaTarget = (lambdaMap / (1 + ctl.fuelTrim / 100)) * (1 - 0.1 * coldness);
      if (s.cranking) lambdaTarget = 0.8;
      if (overrunFuel) lambdaTarget = Math.min(lambdaTarget, 0.9);
      let cmdCycle = airCycle / (fuel.stoich * lambdaTarget);
      const injKgsMax = spec.injectorKgsMax ?? 0;
      const injMax = injKgsMax * (ctl.fuelIncompatible ? 0.7 : 1);
      const capKgs = Math.min(injMax, spec.pumpKgs);
      const capCycle = capKgs / Math.max(nCyc, 1e-6);
      injectorDuty = (cmdCycle * nCyc) / (injKgsMax / INJECTOR_DUTY_MAX);
      if (cmdCycle > capCycle) {
        fuelLimited = true;
        cmdCycle = capCycle;
      }
      lambda = cmdCycle > 1e-12 ? airCycle / (fuel.stoich * cmdCycle) : 99;
      fuelCycle = cmdCycle * (1 - fuelCut);
    }
    s.fuelLimited = fuelLimited && s.running && pedal > 0.5;
    s.smokeLimited = smokeLimited;
    s.injectorDuty = clamp(injectorDuty, 0, 1.5);
    s.lambdaTarget = lambdaTarget;
    s.fuelFlow = fuelCycle * nCyc;

    // 4. Combustion
    const timingMap = Ecu.lookupMap(ctl, "ignition", rpm, diesel ? s.throttle : load);
    const mbt = Combustion.mbtTiming(spec, rpm, load);
    let knock = 0;
    let misfire = 0;
    let timing: number;
    if (diesel) {
      timing = timingMap + ctl.timingOffset + timingAdjust;
      s.knockLimit = 99;
    } else {
      const q = spec.knockControl;
      const penalty = s.knockRetard * (1 - q) * 0.8;
      timing = timingMap + ctl.timingOffset + timingAdjust - s.knockRetard - penalty;
      const kl = Combustion.knockLimit(spec, rpm, load, s.chargeTemp, coolant, fuel.octane, Math.min(lambda, 1.4));
      s.knockLimit = kl;
      if (fuelCycle > 0 && load > 0.45) knock = clamp((timing - kl) / 4, 0, 3) * smoothstep(0.45, 0.85, load);
      if (ctl.knockControl) {
        if (knock > 0.02) s.knockRetard = Math.min(s.knockRetard + dt * 35 * knock * (0.6 + 0.4 * q), 18);
        else s.knockRetard = Math.max(s.knockRetard - dt * 1.5 * q, 0);
      } else {
        s.knockRetard = Math.max(s.knockRetard - dt * 3, 0);
      }
      // Spark blow-out: dense charge resists the spark.
      const blowoutAt = 2.0 * spec.coilEnergy * (spec.isRotary ? 0.9 : 1);
      misfire = clamp((load - blowoutAt) / 0.5, 0, 0.7);
    }
    timing = clamp(timing, -20, 60);
    s.timing = timing;
    s.mbt = mbt;
    s.knock = knock;
    s.misfire = misfire;
    if (knock > 0.25) {
      if (!s.knockEdge) {
        s.knockEdge = true;
        this.pushEvent({ t: "Knock", i: knock });
      }
    } else if (knock < 0.1) {
      s.knockEdge = false;
    }

    const burnFrac = (1 - ignCut) * (1 - misfire);
    const unburnt = fuelCycle > 0 ? 1 - burnFrac : 0;
    s.fuelCut = fuelCut;
    s.ignitionCut = ignCut;
    s.cutFraction = 1 - (1 - fuelCut) * burnFrac;
    s.unburnt = unburnt;

    let damageEff = 1;
    for (const [key, weight] of HEALTH_EFFECTS) damageEff *= 1 - weight * (1 - health[key] / 100);
    const eta =
      this.etaBase *
      (0.9 + 0.1 * clamp(rpm / 3000, 0, 1)) *
      (1 - (0.08 * this.wear) / 100) *
      (1 - 0.05 * coldness) *
      damageEff;
    const timingEff = Combustion.timingEfficiency(timing, mbt);
    let work = 0;
    if (fuelCycle > 0) {
      if (diesel) {
        work = fuelCycle * fuel.lhv * 1e6 * eta * timingEff * Combustion.dieselLambdaGain(lambda) * burnFrac;
      } else {
        // Air-limited energy at stoichiometric, scaled by the mixture.
        const stoichFuel = airCycle / fuel.stoich;
        work = stoichFuel * fuel.lhv * 1e6 * eta * timingEff * Combustion.lambdaGain(lambda) * burnFrac;
      }
    }
    // Idle lope: cam overlap and idle quality make the idle hunt rhythmically.
    if (s.running && pedal < 0.1 && rpm < idleTarget + 600) {
      const t = this.time;
      work *= 1 + this.lopeAmp * (0.7 * Math.sin(TWO_PI * 1.6 * t) + 0.3 * Math.sin(TWO_PI * 0.7 * t + 1.3));
    }
    const tInd = work / FOUR_PI;
    s.lambda = fuelCycle > 0 ? lambda : s.lambda;
    s.afr = s.lambda * fuel.stoich;

    // 5. Losses and crankshaft dynamics
    const nk = rpm / 1000;
    const oilFriction = 1 + 0.5 * clamp((80 - s.oil) / 60, 0, 1);
    const bearingDrag = 1 + 0.4 * (1 - health.MainBearings / 100);
    const fmep = (FMEP_C0 + FMEP_C1 * nk + FMEP_C2 * nk * nk) * spec.frictionScale * oilFriction * bearingDrag;
    const tFric = rpm > 0.5 ? (fmep * 1000 * vd) / FOUR_PI : 0;
    const tPump = rpm > 0.5 ? ((s.pExh - map) * 1000 * vd) / FOUR_PI : 0;
    const tAcc = rpm > 0.5 ? (1.5 + 0.0006 * rpm) * spec.displacement ** 0.6 + 1.2 * s.fan : 0;
    const tStarter = starterOn ? this.starterTorque * clamp(1 - rpm / 420, 0, 1) : 0;
    const tBrake = tInd - tFric - tPump - tAcc;
    let tSeize = 0;
    if (s.failed && s.failedComponent && SEIZE_COMPONENTS.has(s.failedComponent)) tSeize = 600;
    const net = tBrake + tStarter - externalLoad - tSeize;
    const inertia = spec.inertia + extraInertia;
    let omega = s.omega + (net / inertia) * dt;
    if (omega < 0) omega = 0;
    s.omega = omega;
    rpm = omega / RPM_TO_RADS;
    s.rpm = rpm;
    s.crank = (s.crank + omega * dt) % FOUR_PI;
    s.indicatedTorque = tInd;
    s.frictionTorque = tFric;
    s.pumpingTorque = tPump;
    s.torque = tBrake;
    s.power = Units.powerKw(tBrake, rpm);
    s.hp = Units.hpFromTorque(tBrake, rpm);
    s.loadFraction = clamp(tInd / Math.max(1, spec.displacement * 120), 0, 1.6);

    // Running / cranking state machine.
    if (s.running) s.runTime += dt;
    else s.runTime = 0;
    if (s.cranking) {
      if (starterOn) s.starterTimer += dt;
      if (combustionOn && tInd > tFric && rpm > idleTarget * 0.7) {
        s.cranking = false;
        s.running = true;
        this.pushEvent({ t: "Start" });
      } else if (s.starterTimer > 6) {
        s.cranking = false;
        s.ignition = false;
        this.pushEvent({ t: "StartFailed", reason: "The engine cranked but did not fire." });
      }
    } else if (s.running) {
      if (!s.ignition) {
        if (rpm < 60) s.running = false;
      } else if (rpm < Math.max(220, idleTarget * 0.38)) {
        s.running = false;
        s.ignition = false;
        this.pushEvent({ t: "Stall" });
      }
    }

    // 6. Exhaust, turbocharger and boost control
    const antiLagAir = antiLag ? 0.15 * kEng * s.pIc : 0;
    const mExh = airflow + s.fuelFlow + antiLagAir;
    const q = mExh / spec.airflowRef;
    const q2 = q * q;
    let pExh: number;
    if (ts) {
      let target: number;
      if (diesel) target = Ecu.lookupRow(ctl, "boost", rpm) + ctl.boostOffset;
      else if (spec.wastegate.solenoid)
        target = Math.max(spec.wastegate.spring, Ecu.lookupRow(ctl, "boost", rpm)) + ctl.boostOffset;
      else target = spec.wastegate.spring;
      s.boostTarget = target;
      const p4 = P_ATM + spec.exhaustDownstreamBp * q2;
      const t3 = (s.egt + 273.15) * spec.heatRetention ** 0.5;
      pExh = Turbo.exhaust(ts, spec, mExh, t3, p4) + spec.exhaustManifoldBp * q2;
      Turbo.control(ts, spec, target, s.boost, s.pIc - P_ATM, s.throttle, dt);
      const surge = Turbo.integrate(ts, dt);
      s.surge = surge;
      s.turboSpeed = Turbo.maxSpeed(ts);
      // Blow-off valve opening edge.
      if (ts.bovOpen > 0.3) {
        if (!s.bovEdge) {
          s.bovEdge = true;
          this.pushEvent({ t: "Bov", kind: spec.bov.kind, i: clamp((s.pIc - map) / 120, 0.1, 1.5) });
        }
      } else if (ts.bovOpen < 0.05) {
        s.bovEdge = false;
      }
      // Compressor surge flutter (no or undersized BOV).
      if (surge > 0.05) {
        s.surgeAccum += surge * 14 * dt;
        while (s.surgeAccum >= 1) {
          s.surgeAccum -= 1;
          this.pushEvent({ t: "Surge", i: surge });
        }
        setWarning(s, "Surge", true, 3);
      } else {
        s.surgeAccum = 0;
      }
      // External / vented wastegate opening under boost.
      if (ts.wastegateOpen > 0.45 && s.boost > 25) {
        if (!s.wastegateEdge) {
          s.wastegateEdge = true;
          this.pushEvent({ t: "Wastegate", i: clamp(ts.wastegateOpen, 0, 1), vented: spec.wastegate.vented });
        }
      } else if (ts.wastegateOpen < 0.2) {
        s.wastegateEdge = false;
      }
      setWarning(s, "BoostCreep", ts.creep > 0.2);
      setWarning(s, "TurboOverspeed", s.turboSpeed > 1);
    } else {
      pExh = P_ATM + spec.exhaustBackpressure * q2;
      s.boostTarget = 0;
      s.turboSpeed = 0;
      s.surge = 0;
    }
    s.pExh = expApproach(s.pExh, pExh, 0.03, dt);

    // Exhaust gas temperature.
    let egtTarget: number;
    if (fuelCycle > 0 && s.running) {
      egtTarget = Combustion.egtTarget(spec, diesel ? lambda : Math.min(lambda, 1.6), load, timing, mbt, unburnt);
    } else if (fuelCycle > 0) {
      egtTarget = 300 + 0.04 * rpm;
    } else {
      egtTarget = Math.max(coolant, ambient) + 60 + 0.02 * rpm;
    }
    if (antiLag) egtTarget = Math.max(egtTarget, 980);
    if (launchActive && ignCut > 0) egtTarget += 120 * ignCut;
    s.egt = expApproach(s.egt, egtTarget, fuelCycle > 0 ? 0.6 : 2.5, dt);

    // Pops, bangs and flames: unburnt fuel meeting hot exhaust.
    if (!diesel && s.running) {
      const heat = clamp((s.egt - 380) / 420, 0, 1);
      let popRate = 0;
      if (overrun) {
        if (ctl.overrunPops > 0) popRate += 14 * ctl.overrunPops * heat;
        else if (s.dfcoTimer < 0.45) popRate += 5 * heat * spec.sound.popPropensity; // burst while the cut engages
      }
      let bangRate = 0;
      if (unburnt > 0.05 && !overrun) bangRate = unburnt * 16 * heat * spec.sound.popPropensity;
      if (antiLag) bangRate += 9;
      popRate *= spec.popAudibility;
      bangRate *= spec.popAudibility;
      s.popAccum += popRate * dt;
      while (s.popAccum >= 1) {
        s.popAccum -= 1;
        this.pushEvent({ t: "Pop", i: clamp(0.35 + 0.65 * heat * (0.5 + ctl.overrunPops), 0.2, 1.2) });
      }
      s.bangAccum += bangRate * dt;
      while (s.bangAccum >= 1) {
        s.bangAccum -= 1;
        const intensity = clamp(0.5 + 0.7 * heat, 0.3, 1.3);
        this.pushEvent({ t: "Bang", i: intensity, flame: intensity > 0.85 && spec.popAudibility >= 1 });
      }
    } else {
      s.popAccum = 0;
      s.bangAccum = 0;
    }

    // 7. Thermal model and oil pressure
    const burnedFuel = s.fuelFlow * burnFrac;
    const fuelPower = burnedFuel * fuel.lhv * 1e6; // W
    const frictionPower = Math.max(0, tFric) * omega;
    const thermostat = spec.thermostat;
    const opening = Math.max(0.04, smoothstep(thermostat - 3, thermostat + 10, coolant));
    const fan = smoothstep(thermostat + 8, thermostat + 14, coolant);
    s.fan = fan;
    const airflowFactor = 0.45 + 0.55 * fan * spec.fanCapacity;
    const qCoolIn = fuelPower * this.heatToCoolant + 0.4 * frictionPower + (s.a2wHeat ?? 0);
    const qOilIn = 0.3 * frictionPower + 0.02 * fuelPower;
    const qRad = spec.radiatorUA * 1000 * opening * airflowFactor * (coolant - ambient);
    const qOilCoolant = this.oilCoolantUA * (s.oil - coolant);
    const qOilCooler = spec.oilCooler * 1200 * airflowFactor * (s.oil - ambient);
    const conv = this.convectionUA;
    const assist = coolant < thermostat - 5 ? WARMUP_ASSIST : 1;
    const scale = this.thermalScale;
    const cCool = spec.coolantMass * 1000;
    const cOil = spec.oilMass * 1000;
    s.coolant = coolant + ((qCoolIn * assist - qRad - conv * (coolant - ambient) + qOilCoolant) / cCool) * dt * scale;
    s.oil = s.oil + ((qOilIn * assist - qOilCoolant - qOilCooler - 0.5 * conv * (s.oil - ambient)) / cOil) * dt * scale;

    const visc = clamp(2.2 * Math.exp(-0.012 * (s.oil - 20)), 0.35, 2.6);
    const relief = 5.2 * spec.oilPump ** 0.35;
    const pumpPressure = 1.1 * spec.oilPump * Math.max(nk, 0) ** 0.75 * visc;
    const oilPressure = Math.min(relief, pumpPressure) * (0.55 + (0.45 * health.MainBearings) / 100);
    s.oilPressure = expApproach(s.oilPressure, oilPressure, 0.15, dt);
    // Bearing loads (and the oil film they need) fall with speed, so the
    // minimum requirement tapers below idle instead of a fixed floor.
    const idleFloor = 0.6 * clamp(rpm / engine.idleRpm, 0.4, 1);
    s.oilRequired = Math.max(idleFloor, (0.25 + 0.38 * nk) * spec.oilDemand);

    // 8. Damage (authoritative only), warnings
    if (this.authoritative && !s.failed && rpm > 1) {
      const ctx = this.ctx;
      ctx.rpm = rpm;
      ctx.specificTorque = Math.max(0, tInd) / spec.displacement;
      ctx.timingOverMbt = timing - mbt;
      ctx.knock = knock;
      ctx.coolant = s.coolant;
      ctx.oilTemp = s.oil;
      ctx.oilPressure = s.oilPressure;
      // Oil pressure takes a moment to build after start-up.
      ctx.oilRequired = s.runTime > 2.5 ? s.oilRequired : 0;
      ctx.egt = s.egt;
      ctx.lambda = fuelCycle > 0 ? lambda : 1;
      ctx.load = load;
      ctx.turboSpeed = s.turboSpeed;
      ctx.surge = s.surge;
      ctx.antiLag = antiLag;
      ctx.filtration = spec.filtration;
      const failure = Damage.step(this, ctx, dt);
      if (failure) {
        const [failedKey, message] = failure;
        s.failed = true;
        s.failedComponent = failedKey;
        s.failure = message;
        s.running = false;
        s.cranking = false;
        s.ignition = false;
        this.pushEvent({ t: "Failure", component: failedKey, message });
      }
    }

    // Live warnings.
    if (s.running) {
      setWarning(s, "OverTemp", s.coolant > 108);
      setWarning(s, "OilTemp", s.oil > 132);
      setWarning(s, "OilPressure", rpm > 400 && s.oilPressure < s.oilRequired * 0.95);
      setWarning(s, "Knock", knock > 0.15 && (!ctl.knockControl || knock > 0.4));
      setWarning(s, "KnockRetard", s.knockRetard > 3);
      setWarning(s, "Lean", !diesel && load > 0.85 && lambda > 1.03 && lambda < 5);
      setWarning(s, "FuelLimit", s.fuelLimited);
      setWarning(s, "Egt", s.egt > spec.egtLimit - 30);
      setWarning(s, "ValveFloat", !spec.isRotary && rpm > spec.valveFloatRpm);
      setWarning(s, "SealSpeed", spec.isRotary && rpm > spec.sealRpmLimit);
      setWarning(s, "RodStress", rpm > spec.rodRpmLimit);
      setWarning(s, "TimingStress", rpm > spec.timingRpmLimit);
      const specific = Math.max(0, tInd) / spec.displacement;
      const weakest = Math.min(spec.blockCapacity, spec.gasketCapacity, spec.pistonCapacity, spec.rodCapacity);
      setWarning(s, "CylinderPressure", specific > weakest);
      setWarning(s, "SparkBlowout", misfire > 0.05);
      setWarning(s, "Smoke", smokeLimited && pedal > 0.6);
      setWarning(s, "Cold", coldness > 0.5 && rpm > engine.redline * 0.6);
      setWarning(s, "FuelIncompatible", ctl.fuelIncompatible === true);
    }
  }

  /** Compact state for the UI (numbers and flags only). */
  snapshot(): Snapshot {
    const s = this.s;
    const snap = {} as Snapshot;
    for (const field of SNAPSHOT_FIELDS) snap[field] = s[field];
    snap.running = s.running;
    snap.cranking = s.cranking;
    snap.limiter = s.limiter;
    snap.launch = s.launchActive;
    snap.failed = s.failed;
    const ts = this.turbo;
    if (ts) {
      snap.turbos = ts.units.map((u) => u.speed);
      snap.wastegate = ts.wastegateOpen;
      snap.bov = ts.bovOpen;
    }
    return snap;
  }

  /** Active warning codes, most severe first. */
  activeWarnings(): string[] {
    const list = Object.keys(this.s.warn);
    list.sort((a, b) => {
      const sa = Damage.WARNINGS[a]?.severity ?? 0;
      const sb = Damage.WARNINGS[b]?.severity ?? 0;
      if (sa === sb) return a < b ? -1 : a > b ? 1 : 0;
      return sb - sa;
    });
    return list;
  }
}
