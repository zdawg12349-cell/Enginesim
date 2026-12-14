// Turbocharger physics for the engine simulation.
//
// Each unit is a compressor + turbine on a shared shaft. The shaft is
// integrated as rotational kinetic energy (E = 1/2 J w^2), so spool-up and
// spool-down come directly from the power balance:
//     dE/dt = P_turbine - P_compressor - P_bearing - P_windage
//
// Compressor map (simplified, smooth):
//   * speed fraction s = w / w_max
//   * zero-flow pressure ratio  PR0(s) = 1 + (PRmax - 1) * s^2
//   * choke (corrected) flow    m_choke(s) = flowMax * (0.25 + 0.75 s)
//   * PR(s, m) = 1 + (PR0 - 1) * (1 - (m/m_choke)^3); beyond choke the stage
//     becomes a restriction (PR < 1), which is what a lagging turbo feels like
//   * efficiency island peaks around 62% of choke flow
//   * surge when flow is very low while the stage holds a high pressure ratio
//
// Turbine: expansion ratio ER = 1 + (m_t / cap)^2 and power
//   P_t = m_t * cp_exh * T3 * eta_t * (1 - ER^-0.25)
// Variable-geometry turbines change the effective `cap` with vane position.
//
// Configurations: Single, Twin (parallel; each unit sees half the flow) and
// Compound (low-pressure stage feeds the high-pressure stage in series; the
// HP turbine and compressor are progressively bypassed at high exhaust flow).

import type { TurboUnit } from "../data/parts";
import { clamp, expApproach, smoothstep } from "../util/math";
import * as Units from "../util/units";
import type { Spec } from "./buildModel";

export const J_PER_INERTIA = 2.4e-5; // kg m^2 of shaft inertia per unit of `inertia`
export const TURBINE_EFFICIENCY = 0.7;
/** Converts a part's turbineCap rating into the flow at which the expansion ratio reaches 2.0 (kg/s). */
export const TURBINE_CAP_SCALE = 0.75;
export const TWIN_SCROLL_BONUS = 1.08; // pulse separation recovers exhaust energy
export const BEARING_LOSS_W = 700; // journal-bearing loss at 100% speed
export const BALL_BEARING_FACTOR = 0.6;
export const WINDAGE_LOSS_W = 2400; // churning loss at 100% speed per 0.3 kg/s of flowMax
export const MAX_SPEED = 1.18; // physical overspeed cap (damage starts above 1.0)
export const AIR_EXP = 0.2857; // (gamma - 1) / gamma for air
export const EXH_EXP = 0.25; // (gamma - 1) / gamma for exhaust gas
export const BOV_CRACK_KPA = 28; // differential (charge - manifold) that opens a BOV
export const IC_DROP_KPA = 6; // intercooler pressure drop at the reference airflow per unit `pressureDrop`

const CP_AIR = Units.CP_AIR;
const CP_EXH = Units.CP_EXHAUST;
const P_ATM = Units.P_ATM;

export interface Unit {
  def: TurboUnit;
  J: number;
  omegaMax: number;
  energy: number;
  speed: number;
  rpm: number;
  pr: number;
  flow: number;
  x: number;
  eff: number;
  er: number;
  inletTemp: number;
  compressorPower: number;
  turbinePower: number;
  surge: number;
}

export interface TurboState {
  config: string;
  units: Unit[];
  hp?: Unit;
  lp?: Unit;
  wastegate: number; // fraction of exhaust flow bypassing the turbine(s)
  wastegateOpen: number; // actuator position 0..1
  vane: number; // VGT vane opening 0 (closed, max drive) .. 1 (open)
  bypass: number; // compound HP-stage bypass 0..1
  bypassInteg: number;
  integ: number; // boost controller integrator
  lastMap?: number;
  boostRate: number;
  lastSpeed?: number;
  speedRate: number;
  pressure: number; // charge pressure after the intercooler (kPa abs)
  target: number; // current boost target (kPa gauge)
  outletTemp: number;
  chargeTemp: number;
  flow: number;
  bovOpen: number;
  bovFlow: number;
  surge: number;
  creep: number;
  flowMaxTotal: number;
  p3: number;
}

function newUnit(def: TurboUnit): Unit {
  return {
    def,
    J: J_PER_INERTIA * def.inertia,
    omegaMax: (def.maxRpm * Math.PI) / 30,
    energy: 0,
    speed: 0,
    rpm: 0,
    pr: 1,
    flow: 0,
    x: 0,
    eff: def.effPeak * 0.6,
    er: 1,
    inletTemp: Units.kelvin(Units.T_AMBIENT),
    compressorPower: 0,
    turbinePower: 0,
    surge: 0,
  };
}

export function create(spec: Spec, ambientC = Units.T_AMBIENT): TurboState {
  const units = spec.turbos.map(newUnit);
  let flowMaxTotal = 0;
  for (const def of spec.turbos) flowMaxTotal += def.flowMax;
  const state: TurboState = {
    config: spec.turboConfig,
    units,
    wastegate: 0,
    wastegateOpen: 0,
    vane: 1,
    bypass: 0,
    bypassInteg: 0,
    integ: 0,
    lastMap: 0,
    boostRate: 0,
    lastSpeed: 0,
    speedRate: 0,
    pressure: P_ATM,
    target: 0,
    outletTemp: Units.kelvin(ambientC),
    chargeTemp: Units.kelvin(ambientC),
    flow: 0,
    bovOpen: 0,
    bovFlow: 0,
    surge: 0,
    creep: 0,
    flowMaxTotal,
    p3: P_ATM,
  };
  if (state.config === "Compound") {
    for (const unit of units) {
      if (unit.def.stage === "HP") state.hp = unit;
      else state.lp = unit;
    }
    if (!state.hp || !state.lp) throw new Error("compound turbo needs HP and LP stages");
  }
  return state;
}

/** Effective turbine flow capacity multiplier for a VGT vane opening (0 closed .. 1 open). */
export function vgtFactor(vane: number): number {
  return 0.3 + 0.9 * vane;
}

/** Pressure ratio delivered by one stage at speed fraction s and corrected flow: [pr, x]. */
export function stagePR(def: TurboUnit, s: number, flow: number): [number, number] {
  const pr0 = 1 + (def.prMax - 1) * s * s;
  const choke = def.flowMax * (0.25 + 0.75 * s);
  const x = flow / choke;
  if (x < 1) return [1 + (pr0 - 1) * (1 - x * x * x), x];
  const over = x - 1;
  return [1 / (1 + 0.1 * over + 0.35 * over * over), x];
}

export function stageEff(def: TurboUnit, s: number, x: number): number {
  const dx = x - 0.62;
  const ds = s - 0.75;
  return def.effPeak * clamp(1 - 1.4 * dx * dx - 0.25 * ds * ds, 0.45, 1);
}

/** Total pressure ratio for a given mass flow; with `commit` the stage operating points are stored. */
export function totalPR(ts: TurboState, flow: number, t1: number, p1: number, commit: boolean): number {
  const corr = Math.sqrt(t1 / 298.15) * (P_ATM / p1);
  if (ts.config === "Compound") {
    const lp = ts.lp!;
    const hp = ts.hp!;
    const [prL, xL] = stagePR(lp.def, lp.speed, flow * corr);
    const effL = stageEff(lp.def, lp.speed, xL);
    const tMid = t1 * (1 + (Math.max(prL, 1) ** AIR_EXP - 1) / effL);
    const pMid = p1 * prL;
    const corrH = flow * Math.sqrt(tMid / 298.15) * (P_ATM / pMid);
    let [prH, xH] = stagePR(hp.def, hp.speed, corrH);
    // The HP bypass valve routes air around the HP compressor.
    prH += (1 - prH) * ts.bypass;
    if (commit) {
      lp.pr = prL;
      lp.flow = flow;
      lp.x = xL;
      lp.eff = effL;
      lp.inletTemp = t1;
      hp.pr = prH;
      hp.flow = flow * (1 - ts.bypass);
      hp.x = xH;
      hp.inletTemp = tMid;
      hp.eff = stageEff(hp.def, hp.speed, xH);
    }
    return prL * prH;
  }
  const n = ts.units.length;
  let sum = 0;
  for (const unit of ts.units) {
    const [pr, x] = stagePR(unit.def, unit.speed, (flow / n) * corr);
    if (commit) {
      unit.pr = pr;
      unit.flow = flow / n;
      unit.x = x;
      unit.inletTemp = t1;
      unit.eff = stageEff(unit.def, unit.speed, x);
    }
    sum += pr;
  }
  return sum / n;
}

/** Flow through an open blow-off valve for a given pressure differential. */
function bovFlow(ts: TurboState, capacity: number, dp: number): number {
  if (capacity <= 0 || dp <= BOV_CRACK_KPA) return 0;
  const open = clamp((dp - BOV_CRACK_KPA) / 25, 0, 1);
  return open * capacity * 0.5 * ts.flowMaxTotal * Math.sqrt(dp / 100);
}

/**
 * Solves the charge-air node: the compressor flow m at which the system's
 * delivered pressure exactly feeds the downstream demand
 *     demand(p2) = kd * p2 + bov((1 - r) * p2)
 * where kd (kg/s per kPa) already includes the throttle ratio r = MAP / p2.
 * Returns the equilibrium charge pressure (kPa abs) and compressor flow.
 */
export function solveCharge(
  ts: TurboState,
  p1: number,
  t1: number,
  kd: number,
  r: number,
  icDrop: number,
  airflowRef: number,
  bovCapacity: number,
): [number, number] {
  const demand = (p2: number) => kd * p2 + bovFlow(ts, bovCapacity, (1 - r) * p2);
  const drop = (flow: number) => {
    const q = flow / airflowRef;
    return icDrop * q * q;
  };
  let hi = demand(p1 * totalPR(ts, 0, t1, p1, false)) + 1e-6;
  let lo = 0;
  for (let i = 0; i < 22; i++) {
    const mid = (lo + hi) * 0.5;
    const p2 = p1 * totalPR(ts, mid, t1, p1, false) - drop(mid);
    if (mid - demand(p2) > 0) hi = mid;
    else lo = mid;
  }
  const flow = (lo + hi) * 0.5;
  const p2 = p1 * totalPR(ts, flow, t1, p1, true) - drop(flow);
  ts.flow = flow;
  ts.bovFlow = bovFlow(ts, bovCapacity, (1 - r) * p2);
  ts.bovOpen = bovCapacity > 0 ? clamp(((1 - r) * p2 - BOV_CRACK_KPA) / 25, 0, 1) : 0;
  return [Math.max(p2, 1), flow];
}

/** Compressor outlet temperature (K) for the committed operating point. */
export function outletTemperature(ts: TurboState, t1: number): number {
  if (ts.config === "Compound") {
    const hp = ts.hp!;
    const prH = Math.max(hp.pr, 1);
    return hp.inletTemp * (1 + (prH ** AIR_EXP - 1) / hp.eff);
  }
  let sum = 0;
  for (const unit of ts.units) sum += t1 * (1 + (Math.max(unit.pr, 1) ** AIR_EXP - 1) / unit.eff);
  return sum / ts.units.length;
}

/** Turbine side: distributes the exhaust flow, computes turbine power and returns p3 (kPa abs). */
export function exhaust(ts: TurboState, spec: Spec, mExh: number, t3: number, p4: number): number {
  const etaT = TURBINE_EFFICIENCY * (spec.twinScroll ? TWIN_SCROLL_BONUS : 1);
  if (ts.config === "Compound") {
    const hp = ts.hp!;
    const lp = ts.lp!;
    const mHp = mExh * (1 - ts.bypass);
    const erH = 1 + (mHp / (hp.def.turbineCap * TURBINE_CAP_SCALE)) ** 2;
    hp.er = erH;
    hp.turbinePower = mHp * CP_EXH * t3 * etaT * (1 - erH ** -EXH_EXP);
    const tAfterHp = t3 * (1 - etaT * (1 - erH ** -EXH_EXP));
    const tLp = tAfterHp * (1 - ts.bypass) + t3 * ts.bypass;
    const mLp = mExh * (1 - ts.wastegate);
    const capL = lp.def.turbineCap * TURBINE_CAP_SCALE * (lp.def.vgt ? vgtFactor(ts.vane) : 1);
    const erL = 1 + (mLp / capL) ** 2;
    lp.er = erL;
    lp.turbinePower = mLp * CP_EXH * tLp * etaT * (1 - erL ** -EXH_EXP);
    ts.p3 = p4 * erL * erH;
    return ts.p3;
  }
  const n = ts.units.length;
  const mT = (mExh * (1 - ts.wastegate)) / n;
  let maxEr = 1;
  for (const unit of ts.units) {
    const cap = unit.def.turbineCap * TURBINE_CAP_SCALE * (unit.def.vgt ? vgtFactor(ts.vane) : 1);
    const er = 1 + (mT / cap) ** 2;
    unit.er = er;
    unit.turbinePower = mT * CP_EXH * t3 * etaT * (1 - er ** -EXH_EXP);
    maxEr = Math.max(maxEr, er);
  }
  ts.p3 = p4 * maxEr;
  return ts.p3;
}

/** Integrates shaft speed from the power balance. Returns the strongest surge intensity (0..1). */
export function integrate(ts: TurboState, dt: number): number {
  let strongest = 0;
  for (const unit of ts.units) {
    const def = unit.def;
    const pr = unit.pr;
    let compressorPower: number;
    if (pr >= 1) {
      compressorPower = (unit.flow * CP_AIR * unit.inletTemp * (pr ** AIR_EXP - 1)) / unit.eff;
    } else {
      // Air forced through a slow compressor windmills it slightly.
      compressorPower = unit.flow * CP_AIR * unit.inletTemp * (pr ** AIR_EXP - 1) * unit.eff;
    }
    const s = unit.speed;
    const bearing = BEARING_LOSS_W * (def.bearing === "Ball" ? BALL_BEARING_FACTOR : 1) * s * s;
    const windage = WINDAGE_LOSS_W * (def.flowMax / 0.3) * s * s * s;
    // Surge: high pressure ratio at very low flow -> flow reversal.
    const xSurge = 0.1 + 0.14 * s;
    let surge = 0;
    if (unit.x < xSurge && pr > 1.2) surge = clamp((xSurge - unit.x) / xSurge, 0, 1) * clamp((pr - 1.2) / 0.5, 0, 1);
    unit.surge = surge;
    strongest = Math.max(strongest, surge);
    const surgeBrake = surge * 0.6 * unit.energy; // reversing flow brakes the wheel hard
    unit.compressorPower = compressorPower;
    const net = unit.turbinePower - compressorPower - bearing - windage - surgeBrake;
    const maxEnergy = 0.5 * unit.J * (unit.omegaMax * MAX_SPEED) ** 2;
    unit.energy = clamp(unit.energy + net * dt, 0, maxEnergy);
    const omega = Math.sqrt((2 * unit.energy) / unit.J);
    unit.speed = omega / unit.omegaMax;
    unit.rpm = (omega * 30) / Math.PI;
  }
  ts.surge = strongest;
  return strongest;
}

/** Speed of the fastest unit (fraction of rated maximum). */
export function maxSpeed(ts: TurboState): number {
  let s = 0;
  for (const unit of ts.units) s = Math.max(s, unit.speed);
  return s;
}

/**
 * Boost control. Gasoline: pneumatic wastegate opening from its spring, or an
 * electronic boost controller (solenoid + ECU) holding the target. Diesel:
 * the ECU governs vane position (VGT) and an electronic wastegate.
 * `mapGauge` is manifold boost; `chargeGauge` is the actuator reference.
 */
export function control(
  ts: TurboState,
  spec: Spec,
  targetGauge: number,
  mapGauge: number,
  chargeGauge: number,
  throttle: number,
  dt: number,
): void {
  ts.target = targetGauge;
  const wg = spec.wastegate;
  const capacity = wg.capacity;
  const err = mapGauge - targetGauge;
  const hasVgt = ts.units.some((u) => u.def.vgt === true);
  // Shaft-speed trend: guards act on where the shaft is heading (0.15 s lead).
  const fastest = maxSpeed(ts);
  const speedRate = (fastest - (ts.lastSpeed ?? fastest)) / Math.max(dt, 1e-4);
  ts.lastSpeed = fastest;
  ts.speedRate = expApproach(ts.speedRate ?? 0, speedRate, 0.08, dt);
  const speedLead = clamp(ts.speedRate, 0, 2) * 0.15;
  let openCmd: number;
  if (spec.isDiesel) {
    // Diesel ECUs model turbo speed and open the vanes/wastegate before the
    // shaft overspeeds. (Compound: the wastegate serves the LP turbine.)
    const guarded = (ts.config === "Compound" ? ts.lp!.speed : fastest) + speedLead;
    const speedGuard = clamp((guarded - 0.93) / 0.06, 0, 1);
    if (hasVgt) {
      // Vanes close (more drive) below target and open above it.
      let integ = ts.integ;
      if (Math.abs(err) < 40) integ = clamp(integ + err * dt * 0.01, -0.35, 0.35);
      ts.integ = integ;
      let vane = clamp(0.5 + err * 0.012 + integ, 0.05, 1);
      if (throttle < 0.05) vane = 1; // no load: vanes open, minimal pumping loss
      vane = Math.max(vane, speedGuard);
      ts.vane = expApproach(ts.vane, vane, 0.1, dt);
      openCmd = Math.max(ts.vane > 0.97 && err > 8 ? clamp((err - 8) / 25, 0, 1) : 0, speedGuard);
    } else {
      let integ = ts.integ;
      if (Math.abs(err) < 40) integ = clamp(integ + err * dt * 0.015, 0, 1);
      ts.integ = integ;
      openCmd = Math.max(clamp(err * 0.02 + integ, 0, 1), speedGuard);
    }
  } else if (wg.solenoid) {
    // The solenoid can only hold the valve shut beyond spring pressure, never
    // open it earlier. Within that, PI control on a predicted boost (rate lead)
    // plus a shaft-speed guard.
    const rate = (mapGauge - (ts.lastMap ?? mapGauge)) / Math.max(dt, 1e-4);
    ts.lastMap = mapGauge;
    ts.boostRate = expApproach(ts.boostRate ?? 0, rate, 0.05, dt);
    const predicted = mapGauge + clamp(ts.boostRate, -200, 400) * 0.18;
    const errP = predicted - targetGauge;
    const physicalMax = clamp((chargeGauge - wg.spring) / (0.15 * wg.spring + 6), 0, 1);
    if (errP < -25) {
      ts.integ = Math.max(ts.integ - dt * 0.5, 0);
      openCmd = 0;
    } else {
      if (Math.abs(err) < 25) ts.integ = clamp(ts.integ + err * dt * 0.02, 0, 1);
      openCmd = clamp(errP * 0.03 + ts.integ, 0, 1);
    }
    const speedGuard = clamp((fastest + speedLead - 0.95) / 0.07, 0, 1);
    openCmd = Math.max(openCmd, speedGuard);
    // Below its spring pressure the valve cannot open at all.
    if (chargeGauge < wg.spring) openCmd = Math.min(openCmd, physicalMax);
  } else {
    openCmd = clamp((chargeGauge - wg.spring) / (0.15 * wg.spring + 6), 0, 1);
  }
  ts.wastegateOpen = expApproach(ts.wastegateOpen, openCmd, 0.06, dt);
  ts.wastegate = ts.wastegateOpen * capacity;
  // Compound: the HP-turbine bypass is the primary boost actuator. It is forced
  // open as the HP compressor nears choke, its turbine chokes, or its shaft
  // nears maximum speed.
  if (ts.config === "Compound") {
    const hp = ts.hp!;
    let integ = ts.bypassInteg ?? 0;
    if (Math.abs(err) < 40) integ = clamp(integ + err * dt * 0.012, -0.5, 0.5);
    ts.bypassInteg = integ;
    let cmd = clamp(0.35 + err * 0.012 + integ, 0, 1);
    if (throttle < 0.05) cmd = 1;
    const forced = Math.max(
      smoothstep(0.82, 1.02, hp.x),
      clamp((hp.speed - 0.93) / 0.06, 0, 1),
      smoothstep(2.4, 3.2, hp.er),
    );
    ts.bypass = expApproach(ts.bypass, Math.max(cmd, forced), 0.12, dt);
    // The LP wastegate only trims boost once the HP stage is bypassed.
    if (ts.bypass < 0.9) {
      ts.wastegateOpen = expApproach(ts.wastegateOpen, 0, 0.06, dt);
      ts.wastegate = ts.wastegateOpen * capacity;
    }
  }
  // Boost creep: wastegate fully open and still well over target.
  ts.creep = ts.wastegateOpen > 0.95 && err > 12 ? clamp((err - 12) / 30, 0, 1) : 0;
}
