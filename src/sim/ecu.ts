// ECU tune data: schema, safe default calibration, capability gating by ECU
// tier, sanitising and patch validation. The game rules are the only writer
// of tune data; the UI sends patches that are validated here.
//
// Map cells are addressed 0-based: ignition[row][col] where rows follow the
// load axis and columns the RPM axis.

import { ENGINE_BY_ID, type EngineDef } from "../data/engines";
import { bilinear, clamp, interp1, lerp, smoothstep } from "../util/math";
import * as Validate from "../util/validate";
import * as Combustion from "./combustion";
import { derive, type Spec } from "./buildModel";

export const RPM_POINTS = 12;
export const LOAD_POINTS = 8;
export const GAS_LOAD_AXIS = [0.2, 0.35, 0.5, 0.7, 0.9, 1.2, 1.6, 2.2]; // manifold pressure ratio
export const DIESEL_LOAD_AXIS = [0.05, 0.15, 0.3, 0.45, 0.6, 0.75, 0.9, 1.0]; // fuel demand fraction

export const TIER_NAMES: Record<number, string> = { 0: "Factory (locked)", 1: "Piggyback", 2: "Standalone", 3: "Race" };

export type LimiterType = "FuelCut" | "IgnitionCut" | "Soft";
export type LaunchCut = "Ignition" | "Fuel";

export interface Tune {
  version: number;
  fuelType: string;
  revLimit: number;
  limiterType: LimiterType;
  idleRpm: number;
  throttleResponse: number;
  fuelTrim: number;
  timingOffset: number;
  boostOffset: number;
  launchEnabled: boolean;
  launchRpm: number;
  launchRetard: number;
  launchCut: LaunchCut;
  decelFuelCut: boolean;
  overrunPops: number;
  antiLag: boolean;
  knockControl: boolean;
  overboostProtection: boolean;
  overboostLimit: number;
  camCrossover: number;
  rpmAxis: number[];
  loadAxis: number[];
  ignition: number[][];
  afr: number[][];
  boost: number[];
  dieselFuel: number[];
}

export type ScalarKey =
  | "revLimit"
  | "idleRpm"
  | "throttleResponse"
  | "fuelTrim"
  | "timingOffset"
  | "boostOffset"
  | "launchRpm"
  | "launchRetard"
  | "overrunPops"
  | "overboostLimit"
  | "camCrossover";
export type BoolKey = "launchEnabled" | "decelFuelCut" | "antiLag" | "knockControl" | "overboostProtection";

export const SCALAR_KEYS: ScalarKey[] = [
  "revLimit",
  "idleRpm",
  "throttleResponse",
  "fuelTrim",
  "timingOffset",
  "boostOffset",
  "launchRpm",
  "launchRetard",
  "overrunPops",
  "overboostLimit",
  "camCrossover",
];
export const BOOL_KEYS: BoolKey[] = ["launchEnabled", "decelFuelCut", "antiLag", "knockControl", "overboostProtection"];

export type Capability = ScalarKey | BoolKey | "fuelType" | "limiterType" | "launchCut" | "maps";

const TIER1: Capability[] = [
  "fuelType",
  "timingOffset",
  "fuelTrim",
  "boostOffset",
  "revLimit",
  "idleRpm",
  "launchEnabled",
  "launchRpm",
];
const TIER2: Capability[] = [
  ...TIER1,
  "launchRetard",
  "launchCut",
  "limiterType",
  "decelFuelCut",
  "overrunPops",
  "knockControl",
  "overboostProtection",
  "overboostLimit",
  "throttleResponse",
  "camCrossover",
  "maps",
];
const TIER3: Capability[] = [...TIER2, "antiLag"];

/** Which settings each ECU tier can change. */
export const CAPABILITIES: Record<number, ReadonlySet<Capability>> = {
  0: new Set<Capability>(["fuelType"]),
  1: new Set(TIER1),
  2: new Set(TIER2),
  3: new Set(TIER3),
};

export function capabilitiesFor(tier: number): ReadonlySet<Capability> {
  return CAPABILITIES[tier] ?? CAPABILITIES[0];
}

const LIMITER_TYPES = new Set<string>(["FuelCut", "IgnitionCut", "Soft"]);
const LAUNCH_CUTS = new Set<string>(["Ignition", "Fuel"]);

function round(x: number, step: number): number {
  return Math.floor(x / step + 0.5) * step;
}

export function rpmAxis(engine: EngineDef): number[] {
  const top = round(engine.limiter + 700, 100);
  const axis: number[] = [];
  for (let i = 0; i < RPM_POINTS; i++) axis.push(round(500 + ((top - 500) * i) / (RPM_POINTS - 1), 50));
  return axis;
}

export function loadAxis(engine: EngineDef): number[] {
  return (engine.fuel === "Diesel" ? DIESEL_LOAD_AXIS : GAS_LOAD_AXIS).slice();
}

function defaultLambda(load: number): number {
  if (load <= 0.7) return 1.0;
  if (load <= 1.0) return lerp(1.0, 0.88, (load - 0.7) / 0.3);
  if (load <= 1.6) return lerp(0.88, 0.8, (load - 1.0) / 0.6);
  return lerp(0.8, 0.76, clamp((load - 1.6) / 0.6, 0, 1));
}

export function copy(tune: Tune): Tune {
  return {
    ...tune,
    rpmAxis: tune.rpmAxis.slice(),
    loadAxis: tune.loadAxis.slice(),
    boost: tune.boost.slice(),
    dieselFuel: tune.dieselFuel.slice(),
    ignition: tune.ignition.map((row) => row.slice()),
    afr: tune.afr.map((row) => row.slice()),
  };
}

const defaultCache = new Map<string, Tune>();

/** Safe factory calibration for an engine with its stock parts. */
export function defaultTune(engineId: string): Tune {
  const cached = defaultCache.get(engineId);
  if (cached) return copy(cached);
  const engine = ENGINE_BY_ID[engineId];
  if (!engine) throw new Error("unknown engine");
  const spec = derive(engineId, engine.stock);
  const diesel = engine.fuel === "Diesel";
  const rAxis = rpmAxis(engine);
  const lAxis = loadAxis(engine);
  const fuel = diesel ? Combustion.FUELS.Diesel : Combustion.FUELS.Pump95;

  const ignition: number[][] = [];
  const afr: number[][] = [];
  lAxis.forEach((load, r) => {
    ignition[r] = [];
    afr[r] = [];
    rAxis.forEach((rpm, c) => {
      if (diesel) {
        ignition[r][c] = round(Combustion.mbtTiming(spec, rpm, load) - 1, 0.5);
        afr[r][c] = round(lerp(1.45, 1.22, load), 0.01);
      } else {
        const lambda = defaultLambda(load);
        const iat = load > 1 ? 48 : 35;
        const mbt = Combustion.mbtTiming(spec, rpm, load);
        const knock = Combustion.knockLimit(spec, rpm, load, iat, 92, fuel.octane, lambda);
        const margin = 2.5;
        ignition[r][c] = round(clamp(Math.min(mbt, knock - margin), 0, 45), 0.5);
        afr[r][c] = round(lambda, 0.01);
      }
    });
  });

  // Boost target table (kPa gauge). Gasoline turbo engines are calibrated to
  // their wastegate spring; diesels build boost from low RPM to the factory target.
  let defaultBoost = 0;
  if (spec.isTurbo) defaultBoost = diesel ? (engine.stockBoost ?? 140) : spec.wastegate.spring;
  const boost = rAxis.map((rpm) => {
    if (diesel && spec.isTurbo) {
      const build = smoothstep(engine.idleRpm, engine.flowPeakRpm * 0.85, rpm);
      const taper = 1 - 0.12 * smoothstep(engine.redline * 0.8, engine.limiter, rpm);
      return round(defaultBoost * (0.25 + 0.75 * build) * taper, 1);
    }
    return defaultBoost;
  });
  const dieselFuel = rAxis.map((rpm) => {
    const x = rpm / engine.redline;
    return round(clamp(0.75 + (0.45 * Math.min(x, 0.45)) / 0.45 - (0.35 * Math.max(0, x - 0.75)) / 0.35, 0.4, 1.0), 0.01);
  });

  const tune: Tune = {
    version: 1,
    fuelType: fuel.id,
    revLimit: engine.limiter,
    limiterType: "FuelCut",
    idleRpm: engine.idleRpm,
    throttleResponse: 0.5,
    fuelTrim: 0,
    timingOffset: 0,
    boostOffset: 0,
    launchEnabled: false,
    launchRpm: round(engine.redline * 0.55, 100),
    launchRetard: 12,
    launchCut: "Ignition",
    decelFuelCut: true,
    overrunPops: 0,
    antiLag: false,
    knockControl: true,
    overboostProtection: true,
    overboostLimit: defaultBoost + 40,
    camCrossover: engine.variableCam ? (spec.variableCam ? spec.variableCam.crossover : 5800) : 0,
    rpmAxis: rAxis,
    loadAxis: lAxis,
    ignition,
    afr,
    boost,
    dieselFuel,
  };
  defaultCache.set(engineId, tune);
  return copy(tune);
}

export type Limits = Record<ScalarKey | "ignitionCell" | "afrCell" | "boostCell" | "dieselFuelCell", [number, number]>;

/** Absolute limits for each scalar setting (independent of tier). */
export function limits(engine: EngineDef): Limits {
  const diesel = engine.fuel === "Diesel";
  return {
    revLimit: [engine.idleRpm + 1500, round(engine.mechanicalLimit * 1.25, 100)],
    idleRpm: [Math.max(500, engine.idleRpm - 200), engine.idleRpm + 600],
    throttleResponse: [0, 1],
    fuelTrim: [-15, 25],
    timingOffset: [-10, 8],
    boostOffset: [0, 120],
    launchRpm: [2000, round(engine.redline * 0.9, 100)],
    launchRetard: [0, 30],
    overrunPops: [0, 1],
    overboostLimit: [20, 400],
    camCrossover: [3500, 8000],
    ignitionCell: diesel ? [-5, 30] : [-10, 50],
    afrCell: diesel ? [1.0, 3.0] : [0.65, 1.2],
    boostCell: [0, 300],
    dieselFuelCell: [0, 1.3],
  };
}

/** Tier-dependent ceiling for the rev limiter. */
export function maxRevLimit(engine: EngineDef, tier: number): number {
  if (tier <= 0) return engine.limiter;
  if (tier === 1) return engine.limiter + 500;
  if (tier === 2) return round(engine.mechanicalLimit * 1.15, 100);
  return round(engine.mechanicalLimit * 1.25, 100);
}

export function validFuel(engine: EngineDef, id: unknown): boolean {
  if (typeof id !== "string" || !Object.prototype.hasOwnProperty.call(Combustion.FUELS, id)) return false;
  return Combustion.FUELS[id].diesel === (engine.fuel === "Diesel");
}

/** Repairs any value into a valid tune for this engine (used on load). Never trusts stored data. */
export function sanitize(engineId: string, tune: unknown): Tune {
  const engine = ENGINE_BY_ID[engineId];
  const defaults = defaultTune(engineId);
  if (!Validate.isPlainObject(tune)) return defaults;
  const lim = limits(engine);
  const out = copy(defaults);
  for (const key of SCALAR_KEYS) {
    const v = tune[key];
    if (Validate.finite(v)) out[key] = clamp(v, lim[key][0], lim[key][1]);
  }
  if (!engine.variableCam) out.camCrossover = 0;
  for (const key of BOOL_KEYS) {
    if (typeof tune[key] === "boolean") out[key] = tune[key] as boolean;
  }
  if (validFuel(engine, tune.fuelType)) out.fuelType = tune.fuelType as string;
  if (typeof tune.limiterType === "string" && LIMITER_TYPES.has(tune.limiterType))
    out.limiterType = tune.limiterType as LimiterType;
  if (typeof tune.launchCut === "string" && LAUNCH_CUTS.has(tune.launchCut)) out.launchCut = tune.launchCut as LaunchCut;
  const copyMap = (name: "ignition" | "afr", l: [number, number]) => {
    const src = tune[name];
    if (!Array.isArray(src)) return;
    for (let r = 0; r < LOAD_POINTS; r++) {
      const row = src[r];
      if (!Array.isArray(row)) continue;
      for (let c = 0; c < RPM_POINTS; c++) {
        const v = row[c];
        if (Validate.finite(v)) out[name][r][c] = clamp(v, l[0], l[1]);
      }
    }
  };
  copyMap("ignition", lim.ignitionCell);
  copyMap("afr", lim.afrCell);
  const copyRow = (name: "boost" | "dieselFuel", l: [number, number]) => {
    const src = tune[name];
    if (!Array.isArray(src)) return;
    for (let c = 0; c < RPM_POINTS; c++) {
      const v = src[c];
      if (Validate.finite(v)) out[name][c] = clamp(v, l[0], l[1]);
    }
  };
  copyRow("boost", lim.boostCell);
  copyRow("dieselFuel", lim.dieselFuelCell);
  return out;
}

export type Patch =
  | { kind: "set"; key: string; value: unknown }
  | { kind: "cells"; map: "ignition" | "afr"; cells: [number, number, number][] }
  | { kind: "row"; map: "boost" | "dieselFuel"; values: number[] }
  | { kind: "reset" };

export type PatchResult = [true, Tune] | [false, string];

/**
 * Validates and applies a patch. Patch shapes:
 *   { kind: "set", key, value }
 *   { kind: "cells", map: "ignition"|"afr", cells: [[row, col, value], ...] }  (0-based row/col)
 *   { kind: "row", map: "boost"|"dieselFuel", values: 12 numbers }
 *   { kind: "reset" }
 */
export function applyPatch(engineId: string, tier: number, tune: Tune, patch: unknown): PatchResult {
  const engine = ENGINE_BY_ID[engineId];
  const caps = capabilitiesFor(tier);
  const lim = limits(engine);
  const [okT, tableOrReason] = Validate.plainTable(patch, 8);
  if (!okT) return [false, tableOrReason as string];
  const p = tableOrReason as Record<string, unknown>;
  const kind = p.kind;
  const out = copy(tune);
  if (kind === "reset") {
    const fresh = defaultTune(engineId);
    fresh.fuelType = tune.fuelType;
    return [true, fresh];
  }
  if (kind === "set") {
    const key = p.key;
    if (typeof key !== "string" || !caps.has(key as Capability))
      return [false, "Your ECU cannot change this setting. Upgrade the ECU to unlock it."];
    let value = p.value;
    if (key === "fuelType") {
      if (!validFuel(engine, value)) return [false, "That fuel is not suitable for this engine."];
      out.fuelType = value as string;
    } else if (key === "limiterType") {
      if (typeof value !== "string" || !LIMITER_TYPES.has(value)) return [false, "Unknown limiter type."];
      out.limiterType = value as LimiterType;
    } else if (key === "launchCut") {
      if (typeof value !== "string" || !LAUNCH_CUTS.has(value)) return [false, "Unknown launch cut type."];
      if (value === "Ignition" && tier < 2) return [false, "Ignition-cut launch control needs a standalone ECU."];
      out.launchCut = value as LaunchCut;
    } else if ((BOOL_KEYS as string[]).includes(key)) {
      if (typeof value !== "boolean") return [false, "Expected on/off."];
      out[key as BoolKey] = value;
    } else if ((SCALAR_KEYS as string[]).includes(key)) {
      const scalar = key as ScalarKey;
      const [okN, why] = Validate.number(value, lim[scalar][0], lim[scalar][1]);
      if (!okN) return [false, why as string];
      let v = value as number;
      if (scalar === "revLimit" && v > maxRevLimit(engine, tier))
        return [false, `This ECU allows a rev limit up to ${maxRevLimit(engine, tier)} RPM.`];
      if (scalar === "timingOffset" && tier === 1) v = clamp(v, -6, 4);
      if (scalar === "boostOffset" && tier === 1) v = clamp(v, 0, 60);
      if (scalar === "camCrossover" && !engine.variableCam) return [false, "This engine has no variable cam."];
      value = v;
      out[scalar] = v;
    } else {
      return [false, "Unknown setting."];
    }
    return [true, out];
  }
  if (kind === "cells") {
    if (!caps.has("maps")) return [false, "Map editing needs a standalone or race ECU."];
    const map = p.map;
    if (map !== "ignition" && map !== "afr") return [false, "Unknown map."];
    const cells = p.cells;
    if (!Array.isArray(cells) || cells.length > RPM_POINTS * LOAD_POINTS) return [false, "Invalid cell list."];
    const l = map === "ignition" ? lim.ignitionCell : lim.afrCell;
    for (const cell of cells) {
      if (!Array.isArray(cell)) return [false, "Invalid cell."];
      const okR = Validate.integer(cell[0], 0, LOAD_POINTS - 1)[0];
      const okC = Validate.integer(cell[1], 0, RPM_POINTS - 1)[0];
      if (!(okR && okC)) return [false, "Invalid cell coordinates."];
      const [okV, why] = Validate.number(cell[2], l[0], l[1]);
      if (!okV) return [false, "Cell value " + String(why)];
      out[map][cell[0] as number][cell[1] as number] = cell[2] as number;
    }
    return [true, out];
  }
  if (kind === "row") {
    const map = p.map;
    if (map === "boost") {
      if (tier < 2) return [false, "Boost-by-RPM tables need a standalone or race ECU."];
    } else if (map === "dieselFuel") {
      if (tier < 2 || engine.fuel !== "Diesel") return [false, "Fuel delivery tables need a standalone or race ECU on a diesel."];
    } else {
      return [false, "Unknown table."];
    }
    const l = map === "boost" ? lim.boostCell : lim.dieselFuelCell;
    const [okA, why] = Validate.numberArray(p.values, RPM_POINTS, l[0], l[1]);
    if (!okA) return [false, why as string];
    const values = p.values as number[];
    for (let c = 0; c < RPM_POINTS; c++) out[map][c] = values[c];
    return [true, out];
  }
  return [false, "Unknown patch."];
}

export interface Resolved {
  fuel: Combustion.FuelType;
  revLimit: number;
  idleRpm: number;
  throttleResponse: number;
  fuelTrim: number;
  timingOffset: number;
  boostOffset: number;
  limiterType: LimiterType;
  launchEnabled: boolean;
  launchRpm: number;
  launchRetard: number;
  launchCut: LaunchCut;
  decelFuelCut: boolean;
  overrunPops: number;
  antiLag: boolean;
  knockControl: boolean;
  overboostProtection: boolean;
  /** undefined = automatic (target + 35 kPa) for ECUs that cannot edit it. */
  overboostLimit: number | undefined;
  camCrossover: number;
  rpmAxis: number[];
  loadAxis: number[];
  ignition: number[][];
  afr: number[][];
  boost: number[];
  dieselFuel: number[];
  fuelIncompatible: boolean;
}

/**
 * Control values the simulation actually uses, with tier gating applied.
 * A downgraded ECU silently falls back to the factory calibration.
 */
export function resolve(spec: Spec, tune: Tune): Resolved {
  const engine = spec.engine;
  const tier = spec.ecuTier;
  const defaults = defaultTune(spec.engineId);
  const caps = capabilitiesFor(tier);
  const pick = <K extends ScalarKey>(key: K): number => (caps.has(key) ? tune[key] : defaults[key]);
  const fuel = Combustion.FUELS[tune.fuelType] ?? Combustion.FUELS[defaults.fuelType];
  const maps = caps.has("maps");
  return {
    fuel,
    revLimit: Math.min(pick("revLimit"), maxRevLimit(engine, tier)),
    idleRpm: pick("idleRpm"),
    throttleResponse: pick("throttleResponse"),
    fuelTrim: pick("fuelTrim"),
    timingOffset: pick("timingOffset"),
    boostOffset: pick("boostOffset"),
    limiterType: caps.has("limiterType") ? tune.limiterType : "FuelCut",
    launchEnabled: caps.has("launchEnabled") ? tune.launchEnabled : false,
    launchRpm: pick("launchRpm"),
    launchRetard: caps.has("launchRetard") ? tune.launchRetard : 4,
    launchCut: caps.has("launchCut") ? tune.launchCut : "Fuel",
    decelFuelCut: caps.has("decelFuelCut") ? tune.decelFuelCut : true,
    overrunPops: caps.has("overrunPops") ? tune.overrunPops : 0,
    antiLag: caps.has("antiLag") ? tune.antiLag : false,
    knockControl: caps.has("knockControl") ? tune.knockControl : true,
    overboostProtection: caps.has("overboostProtection") ? tune.overboostProtection : true,
    overboostLimit: caps.has("overboostLimit") ? tune.overboostLimit : undefined,
    camCrossover: caps.has("camCrossover") ? tune.camCrossover : spec.variableCam ? spec.variableCam.crossover : 0,
    rpmAxis: defaults.rpmAxis,
    loadAxis: defaults.loadAxis,
    ignition: maps ? tune.ignition : defaults.ignition,
    afr: maps ? tune.afr : defaults.afr,
    boost: maps ? tune.boost : defaults.boost,
    dieselFuel: maps ? tune.dieselFuel : defaults.dieselFuel,
    // Fuel the injectors cannot handle (E85 without flex injectors) is a hard
    // fuelling limit in the simulation (very lean).
    fuelIncompatible: fuel.requiresE85Injectors && !spec.e85Capable,
  };
}

export function lookupMap(resolved: Resolved, map: "ignition" | "afr", rpm: number, load: number): number {
  return bilinear(resolved.loadAxis, resolved.rpmAxis, resolved[map], load, rpm);
}

export function lookupRow(resolved: Resolved, row: "boost" | "dieselFuel", rpm: number): number {
  return interp1(resolved.rpmAxis, resolved[row], rpm);
}
