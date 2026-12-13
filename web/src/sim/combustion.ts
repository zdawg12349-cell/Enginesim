// Combustion relationships shared by the simulation, the default ECU
// calibration generator and the tuning UI's safety indicators.
//
// These are simplified, smooth engineering fits (not CFD): they reproduce the
// well-known trends of spark-ignition and compression-ignition engines:
//   * best torque timing (MBT) advances with RPM and retards with load;
//   * the knock-limited spark advance drops with load/boost, compression,
//     intake temperature and coolant temperature, and rises with octane,
//     RPM and richer mixtures;
//   * power peaks slightly rich of stoichiometric (lambda ~0.88).

import { clamp, interp1 } from "../util/math";

export interface FuelType {
  id: string;
  name: string;
  octane: number;
  stoich: number;
  lhv: number; // MJ/kg
  chargeCooling: number; // C of intake cooling from evaporation
  diesel: boolean;
  requiresE85Injectors: boolean;
}

export interface CombustionSpec {
  fuel: string;
  architecture: string;
  compression: number;
  knockResist?: number;
}

function fuel(
  id: string,
  name: string,
  octane: number,
  stoich: number,
  lhv: number,
  chargeCooling: number,
  diesel: boolean,
  requiresE85Injectors: boolean,
): FuelType {
  return { id, name, octane, stoich, lhv, chargeCooling, diesel, requiresE85Injectors };
}

export const FUELS: Record<string, FuelType> = {
  Pump91: fuel("Pump91", "Pump 91 RON", 91, 14.7, 43.4, 0, false, false),
  Pump95: fuel("Pump95", "Pump 95 RON", 95, 14.7, 43.4, 0, false, false),
  Pump98: fuel("Pump98", "Pump 98 RON", 98, 14.7, 43.2, 0, false, false),
  Race104: fuel("Race104", "Race 104 Unleaded", 104, 14.4, 43.0, 1, false, false),
  E85: fuel("E85", "E85 Ethanol", 108, 9.8, 29.2, 9, false, true),
  Diesel: fuel("Diesel", "Diesel (EN 590)", 0, 14.5, 42.8, 0, true, false),
  DieselPremium: fuel("DieselPremium", "Premium Diesel (high cetane)", 0, 14.5, 43.0, 0, true, false),
};

export const GAS_FUEL_ORDER = ["Pump91", "Pump95", "Pump98", "Race104", "E85"];
export const DIESEL_FUEL_ORDER = ["Diesel", "DieselPremium"];

/** Gross indicated efficiency for a given compression ratio. */
export function indicatedEfficiency(spec: CombustionSpec, cr: number): number {
  if (spec.fuel === "Diesel") {
    // Ideal diesel-cycle trend, scaled to real indicated efficiency.
    return (0.47 * (1 - cr ** -0.3)) / (1 - 16.5 ** -0.3);
  }
  // Otto cycle with gamma ~1.3, scaled to typical real indicated values.
  const otto = 1 - cr ** -0.3;
  const scale = spec.architecture === "Rotary" ? 0.76 : 0.84;
  return otto * scale;
}

/** Best-torque spark timing (degrees BTDC). `load` is manifold pressure ratio. */
export function mbtTiming(spec: CombustionSpec, rpm: number, load: number): number {
  if (spec.fuel === "Diesel") {
    // Start of injection for best torque (diesels need little advance).
    return 3 + 9 * clamp(rpm / 4000, 0.1, 1.3) + 2.5 * clamp(load, 0, 1.2);
  }
  const rpmTerm = clamp(rpm / 6000, 0.15, 1.35) ** 0.55;
  const loadTerm = 1.25 - 0.35 * Math.min(load, 2.6);
  let mbt = 14 + 20 * rpmTerm * loadTerm;
  if (spec.architecture === "Rotary") mbt *= 0.8;
  return Math.max(mbt, 6);
}

/** Knock-limited spark advance (degrees BTDC) for gasoline engines. */
export function knockLimit(
  spec: CombustionSpec,
  rpm: number,
  load: number,
  iat: number,
  coolant: number,
  octane: number,
  lambda: number,
  cr?: number,
): number {
  const compression = cr ?? spec.compression;
  const base = 46 - 3.2 * (compression - 9.5);
  const loadTerm = -21 * Math.max(load, 0.05) ** 0.8;
  const rpmTerm = 6 * clamp((rpm - 1500) / 5000, 0, 1.2);
  const octaneTerm = 1.6 * (octane - 95);
  const iatTerm = -0.1 * (iat - 30);
  const coolantTerm = -0.12 * Math.max(0, coolant - 92);
  const lambdaTerm = 9 * (1 - clamp(lambda, 0.65, 1.4));
  let limit = base + loadTerm + rpmTerm + octaneTerm + iatTerm + coolantTerm + lambdaTerm + (spec.knockResist ?? 0);
  // Long, moving combustion chamber: less advance tolerated.
  if (spec.architecture === "Rotary") limit -= 4;
  return limit;
}

/** Efficiency multiplier for spark/injection timing relative to MBT. */
export function timingEfficiency(timing: number, mbt: number): number {
  const delta = timing - mbt;
  const factor = delta < 0 ? 1 - 0.00055 * delta * delta : 1 - 0.0009 * delta * delta;
  return clamp(factor, 0.2, 1);
}

// Gasoline power multiplier vs. lambda, applied to air-limited fuel energy.
// Peak (1.04) at ~0.88; misfire at the extremes.
const LAMBDA_AXIS = [0.5, 0.6, 0.7, 0.8, 0.88, 0.95, 1.0, 1.1, 1.2, 1.3, 1.45, 1.6];
const LAMBDA_GAIN = [0.35, 0.72, 0.94, 1.02, 1.04, 1.025, 1.0, 0.965, 0.92, 0.85, 0.65, 0.3];

export function lambdaGain(lambda: number): number {
  return interp1(LAMBDA_AXIS, LAMBDA_GAIN, lambda);
}

/** Diesel combustion completeness vs. lambda (smoke-limited below ~1.2). */
export function dieselLambdaGain(lambda: number): number {
  if (lambda >= 1.25) return 1;
  return clamp(0.55 + (0.45 * (lambda - 0.85)) / 0.4, 0.4, 1);
}

/** Steady-state exhaust gas temperature estimate (C) used as a target. */
export function egtTarget(
  spec: CombustionSpec,
  lambda: number,
  load: number,
  timing: number,
  mbt: number,
  cutFraction: number,
): number {
  if (spec.fuel === "Diesel") {
    const base = 120 + 760 / clamp(lambda, 0.9, 6);
    return base + 6 * Math.max(0, mbt - timing);
  }
  const base = 430 + 330 * clamp(load, 0, 2.6) ** 0.6;
  const retard = 9 * Math.max(0, mbt - timing);
  const lean = 380 * clamp(lambda - 0.92, 0, 0.5);
  const rich = -450 * clamp(0.9 - lambda, 0, 0.3);
  const afterburn = 260 * cutFraction;
  let egt = base + retard + lean + rich + afterburn;
  if (spec.architecture === "Rotary") egt += 90; // long expansion path: rotaries run hot
  return clamp(egt, 250, 1150);
}
