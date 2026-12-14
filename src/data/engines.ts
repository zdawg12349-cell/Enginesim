// The 17 engine configurations. These are ORIGINAL designs for this project
// (names are fictional). The data lives in generated/engines.json, exported
// from the original Luau definitions by tests/tools/export_web_data.luau
// (both in the git history up to commit 8ce85e5) and now maintained here;
// see the field notes below.
//
// Units: millimetres for geometry, litres for displacement, RPM, kg*m^2 for
// inertia, kW/K for heat-rejection coefficients.
//
//   bankAngle        V angle between banks; 180 for a boxer; 0 inline
//   firingOrder      cylinder numbers in firing sequence; rotary uses rotor order
//   bankOf           which bank (1 or 2) each cylinder number sits on
//   vePeak           stock volumetric efficiency at its best RPM
//   flowPeakRpm      RPM of peak VE with stock parts
//   veWidthLow/High  how quickly VE falls away below/above the peak (RPM)
//   valveFloatRpm    stock valve-spring float threshold
//   inertia          crank, flywheel and clutch rotating inertia (kg m^2)
//   mechanicalLimit  stock bottom-end RPM capability (rods/bearings)
//   sound            audio profile: bank family + per-engine voicing
//   stockBoost       diesel factory boost target (kPa gauge)

import raw from "./generated/engines.json";

export type Fuel = "Gasoline" | "Diesel";
export type Architecture = "Inline" | "V" | "Boxer" | "Rotary";

export interface EngineSound {
  family: string;
  exhaustGain: number;
  intakeGain: number;
  mechGain: number;
  idleLope: number;
  tone: number;
  popPropensity: number;
  highCamFamily?: string;
  equalLengthFamily?: string;
}

export interface EngineVisual {
  blockMaterial: string;
  coverColor: string;
  coverStyle: string;
  accent: string;
  label: string;
}

export interface EngineUnlock {
  minBestHp?: number;
  minBuildsCompleted?: number;
  text: string;
}

export interface EngineDef {
  id: string;
  order: number;
  name: string;
  tagline: string;
  description: string;
  category: string;
  fuel: Fuel;
  architecture: Architecture;
  cylinders: number;
  bankAngle: number;
  firingOrder: number[];
  bankOf: number[];
  bore: number;
  stroke: number;
  rodLength: number;
  boreSpacing: number;
  compression: number;
  valvesPerCylinder: number;
  cams: string;
  timingDrive: string;
  idleRpm: number;
  redline: number;
  limiter: number;
  mechanicalLimit: number;
  valveFloatRpm: number;
  inertia: number;
  vePeak: number;
  flowPeakRpm: number;
  veWidthLow: number;
  veWidthHigh: number;
  frictionScale: number;
  coolingUA: number;
  stockInjectorCc: number;
  stockPumpLph: number;
  stockInjectorMg?: number;
  stockBoost?: number;
  strengthMult?: number;
  itbReadyHead?: boolean;
  variableCam?: boolean;
  chamberCc?: number;
  rotors?: number;
  rotor?: { eccentricity: number; generatingRadius: number; width: number };
  price: number;
  partPriceMultiplier: number;
  unlock?: EngineUnlock;
  stock: Record<string, string>;
  visual: EngineVisual;
  sound: EngineSound;
}

export const ENGINES: readonly EngineDef[] = raw as unknown as EngineDef[];

export const ENGINE_BY_ID: Readonly<Record<string, EngineDef>> = Object.fromEntries(ENGINES.map((e) => [e.id, e]));

export function getEngine(id: unknown): EngineDef | undefined {
  if (typeof id !== "string" || !Object.prototype.hasOwnProperty.call(ENGINE_BY_ID, id)) return undefined;
  return ENGINE_BY_ID[id];
}

/**
 * Swept volume in litres for the given bore/stroke (mm). Rotary engines report
 * the conventional "equivalent" displacement: 2 x chamber volume x rotors,
 * because each rotor completes one full four-phase cycle per eccentric-shaft
 * revolution.
 */
export function displacementLitres(engine: EngineDef, boreMm?: number, strokeMm?: number): number {
  if (engine.architecture === "Rotary") return ((engine.chamberCc ?? 0) * (engine.rotors ?? 0) * 2) / 1000;
  const bore = boreMm ?? engine.bore;
  const stroke = strokeMm ?? engine.stroke;
  return ((Math.PI / 4) * (bore / 10) ** 2 * (stroke / 10) * engine.cylinders) / 1000;
}

/** Combustion events per second (four-stroke: cylinders/2 per revolution; rotary: one per rotor per rev). */
export function firingFrequency(engine: EngineDef, rpm: number): number {
  if (engine.architecture === "Rotary") return ((engine.rotors ?? 0) * rpm) / 60;
  return ((engine.cylinders / 2) * rpm) / 60;
}
