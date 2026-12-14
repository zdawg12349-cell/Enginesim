// Derives a single physical specification ("spec") from an engine definition
// and its installed parts. Every downstream system (simulation, dyno, audio,
// animation, UI stats) reads this spec, so changing a part changes behaviour
// everywhere consistently.

import { ENGINE_BY_ID, displacementLitres, type EngineDef } from "../data/engines";
import { PART_BY_ID, type Mods, type TurboUnit } from "../data/parts";
import { clamp, smoothstep } from "../util/math";
import * as Compatibility from "./compatibility";
import type { Installed } from "./compatibility";

/** Stand-in for limits that do not apply to an architecture. Finite so specs stay serialisable. */
export const NO_LIMIT = 1e6;

// Global calibration constants (documented so they are not magic numbers).
export const COOLING_SCALE = 1.45; // converts engine coolingUA to kW/K at full fan airflow
export const GAS_DENSITY = 0.745; // kg/L gasoline
export const INJECTOR_DUTY_MAX = 0.88;
// Specific load (Nm of indicated torque per litre) a stock block/gasket/rod
// set is designed to contain. Parts multiply these.
export const RATING_BLOCK = { Gasoline: 175, Diesel: 260 };
export const RATING_GASKET = { Gasoline: 165, Diesel: 250 };
export const RATING_PISTON = { Gasoline: 170, Diesel: 255 };
export const RATING_ROD = { Gasoline: 185, Diesel: 270 };

export interface VeProfile {
  vePeak: number;
  peakRpm: number;
  widthLow: number;
  widthHigh: number;
}

export interface SoundSpec {
  family: string;
  highCamFamily?: string;
  exhaustGain: number;
  intakeGain: number;
  mechGain: number;
  tone: number;
  popPropensity: number;
  mufflerKind: string;
  mufflerAttenuation: number;
  mufflerHighCut: number;
  pipeDiameter: number;
  resonator: string;
  catalyst: string;
  hasPiping: boolean;
  hasMuffler: boolean;
  intakeDb: number;
  itb: boolean;
  bovKind: string;
  wastegateVented: boolean;
  wastegateExternal: boolean;
  gearWhine: number;
  valvetrainNoise: number;
  idleLope: number;
  turboWhines: string[];
  exhaustLevel: number;
  exhaustLinear: number;
}

export interface Spec {
  engineId: string;
  engine: EngineDef;
  fuel: "Gasoline" | "Diesel";
  architecture: string;
  cylinders: number;
  rotors?: number;
  isRotary: boolean;
  isDiesel: boolean;
  bore: number;
  stroke: number;
  displacement: number;
  displayDisplacement: number;
  compression: number;
  firingsPerRev: number;
  recipMass: number;
  inertia: number;
  idleQuality: number;
  vePeak: number;
  flowPeakRpm: number;
  veWidthLow: number;
  veWidthHigh: number;
  lowEndLoss: number;
  variableCam?: { crossover: number; low: VeProfile; high: VeProfile };
  airflowRef: number;
  filterRestriction: number;
  filtration: number;
  iatDelta: number;
  intakeSoundDb: number;
  itb: boolean;
  throttleAreaMax: number;
  plenumVolume: number;
  unthrottled: boolean;
  exhaustBackpressure: number;
  exhaustManifoldBp: number;
  exhaustDownstreamBp: number;
  heatRetention: number;
  equalLength: boolean;
  twinScroll: boolean;
  injectorMgMax?: number;
  railBar?: number;
  injectorCc?: number;
  injectorKgsMax?: number;
  pumpKgs: number;
  e85Capable: boolean;
  coilEnergy: number;
  glowPreheat: number;
  coldIdle: number;
  knockResist: number;
  efficiencyMult: number;
  ecuTier: number;
  knockControl: number;
  blockCapacity: number;
  gasketCapacity: number;
  pistonCapacity: number;
  rodCapacity: number;
  bearingLoad: number;
  balance: number;
  egtLimit: number;
  heatTolerance: number;
  rodRpmLimit: number;
  valveFloatRpm: number;
  sealRpmLimit: number;
  sealStrength: number;
  sealWear: number;
  springDeficit: number;
  timingRpmLimit: number;
  gearWhine: number;
  valvetrainNoise: number;
  frictionScale: number;
  radiatorUA: number;
  fanCapacity: number;
  thermostat: number;
  oilCooler: number;
  oilPump: number;
  oilDemand: number;
  coolantMass: number;
  oilMass: number;
  turboConfig: string;
  turbos: TurboUnit[];
  isTurbo: boolean;
  intercooler: { effectiveness: number; pressureDrop: number; volume: number; airToWater: boolean };
  wastegate: { capacity: number; spring: number; solenoid: boolean; external: boolean; vented: boolean };
  bov: { kind: string; capacity: number };
  sound: SoundSpec;
  popAudibility: number;
  canStart: boolean;
  blockers: string[];
  warnings: string[];
  progressDone: number;
  progressTotal: number;
  stockBlock: boolean;
  weightKg: number;
}

function mods(installed: Installed, slot: string): Mods | undefined {
  if (!Object.prototype.hasOwnProperty.call(installed, slot)) return undefined;
  const part = PART_BY_ID[installed[slot]];
  return part ? part.mods : undefined;
}

// eslint-disable-next-line @typescript-eslint/no-explicit-any
function get<T = any>(m: Mods | undefined, key: string, fallback: T): T {
  if (m === undefined) return fallback;
  const v = m[key];
  return v === undefined || v === null ? fallback : (v as T);
}

const RESONATOR_DB: Record<string, number> = { Chambered: 4, Helmholtz: 2.5, StraightThrough: 1.5, None: 0 };
const CATALYST_DB: Record<string, number> = { Stock: 2.5, HighFlow: 1.2, DPF: 4.5, None: 0 };
const CATALYST_OPEN: Record<string, number> = { None: 1.2, HighFlow: 1.0, Stock: 0.75, DPF: 0.25 };

export function derive(engineId: string, installed: Installed): Spec {
  const engine = ENGINE_BY_ID[engineId];
  if (!engine) throw new Error("unknown engine " + String(engineId));
  const fuel = engine.fuel;
  const isRotary = engine.architecture === "Rotary";
  const isDiesel = fuel === "Diesel";

  const block = mods(installed, "Block");
  const crank = mods(installed, "Crankshaft");
  const bearings = mods(installed, "MainBearings");
  const rods = mods(installed, "ConnectingRods");
  const pistons = mods(installed, "Pistons");
  const head = mods(installed, "CylinderHead");
  const gasket = mods(installed, "HeadGasket");
  const cam = mods(installed, "Camshaft");
  const valves = mods(installed, "Valvetrain");
  const timing = mods(installed, "Timing");
  const oil = mods(installed, "Lubrication");
  const intake = mods(installed, "IntakeManifold");
  const air = mods(installed, "AirIntake");
  const fuelSys = mods(installed, "FuelSystem");
  const ign = mods(installed, "Ignition");
  const ecu = mods(installed, "ECU");
  const cooling = mods(installed, "Cooling");
  const exman = mods(installed, "ExhaustManifold");
  const turbo = mods(installed, "Turbo");
  const ic = mods(installed, "Intercooler");
  const wg = mods(installed, "Wastegate");
  const bov = mods(installed, "BlowOff");
  const pipe = mods(installed, "ExhaustPiping");
  const muffler = mods(installed, "Muffler");

  // Geometry & displacement
  const bore = (engine.bore ?? 0) + get(block, "boreDelta", 0);
  const stroke = (engine.stroke ?? 0) * get(crank, "strokeMult", 1);
  const displacement = displacementLitres(engine, bore, stroke); // air-equivalent litres
  const displayDisplacement = isRotary ? ((engine.chamberCc ?? 0) * (engine.rotors ?? 0)) / 1000 : displacement;
  const compression = clamp(
    engine.compression + get(pistons, "crDelta", 0) + get(head, "crDelta", 0) + get(gasket, "crDelta", 0),
    7,
    isDiesel ? 21 : 15,
  );
  const firingsPerRev = isRotary ? (engine.rotors ?? 0) : engine.cylinders / 2;

  // Rotating assembly
  const recipMass = get(pistons, "massMult", 1) * 0.6 + get(rods, "massMult", 1) * 0.4;
  const inertia = engine.inertia * get(crank, "inertiaMult", 1) * (0.88 + 0.12 * recipMass);
  let idleQuality =
    get(cam, "idleQuality", 1) * (1 - get(crank, "idlePenalty", 0)) * (1 - get(fuelSys, "idlePenalty", 0));
  idleQuality = clamp(idleQuality + get(ign, "idleBonus", 0), 0.15, 1);

  // Airflow: volumetric efficiency curve
  const flowProduct =
    get(head, "flowMult", 1) * get(cam, "lift", 1) * get(intake, "flowMult", 1) * get(exman, "flowMult", 1);
  const vePeak = clamp(engine.vePeak * flowProduct ** 0.85, 0.5, 1.25);
  const flowPeakRpm =
    engine.flowPeakRpm +
    get(head, "rpmShift", 0) +
    get(cam, "rpmShift", 0) +
    get(intake, "runnerShift", 0) +
    get(exman, "scavengeShift", 0);
  const veWidthLow = engine.veWidthLow * get(cam, "widthMult", 1) * get(intake, "widthMult", 1);
  const veWidthHigh = engine.veWidthHigh * get(cam, "widthMult", 1) ** 0.5;
  const lowEndLoss = get(head, "lowEndLoss", 0);
  let variableCam: Spec["variableCam"];
  const variable = get<Mods | null>(cam, "variable", null);
  if (variable) {
    const profile = (v: Mods): VeProfile => ({
      vePeak: clamp(vePeak * v.lift, 0.5, 1.25),
      peakRpm: flowPeakRpm + v.rpmShift,
      widthLow: veWidthLow * v.widthMult,
      widthHigh: veWidthHigh * v.widthMult,
    });
    variableCam = { crossover: variable.crossover, low: profile(variable.low), high: profile(variable.high) };
  }

  // Induction. Air filter restriction: pressure drop (kPa) = coeff * (massflow/ref)^2
  // where ref is the engine's approximate peak NA airflow.
  const airflowRef = (displacement / 1000) * 1.18 * (engine.redline / 120) * vePeak; // kg/s
  const filterRestriction = 3.2 * (air ? air.restriction : 0.25);
  const filtration = air ? air.filtration : 3.0;
  const iatDelta = air ? air.iatDelta : 5;
  const intakeSoundDb = air ? air.sound : 7;
  const itb = get<boolean>(intake, "itb", false) === true;
  // Throttle area sized so the stock engine sees ~2-3 kPa drop at peak flow.
  let throttleAreaMax = 1.05e-3 * displacement * (engine.redline / 7000) * get(intake, "throttleArea", 1);
  if (itb) throttleAreaMax *= 1.25;
  const plenumVolume = (displacement / 1000) * 1.3 * get(intake, "plenum", 1); // m^3

  // Exhaust
  const manifoldBp = get(exman, "backpressure", 1);
  const pipeBp = pipe ? pipe.backpressure : 0.05;
  const mufflerBp = muffler ? muffler.backpressure : pipe ? 0.08 : 0;

  const spec = {
    engineId,
    engine,
    fuel,
    architecture: engine.architecture,
    cylinders: engine.cylinders,
    rotors: engine.rotors,
    isRotary,
    isDiesel,
    bore,
    stroke,
    displacement,
    displayDisplacement,
    compression,
    firingsPerRev,
    recipMass,
    inertia,
    idleQuality,
    vePeak,
    flowPeakRpm,
    veWidthLow,
    veWidthHigh,
    lowEndLoss,
    variableCam,
    airflowRef,
    filterRestriction,
    filtration,
    iatDelta,
    intakeSoundDb,
    itb,
    throttleAreaMax,
    plenumVolume,
    unthrottled: isDiesel,
    // Backpressure (kPa above ambient) at the reference flow, before any turbine.
    exhaustBackpressure: 4 * manifoldBp + 9 * pipeBp + 7 * mufflerBp,
    // Turbo engines: the manifold sits upstream of the turbine, piping and muffler downstream.
    exhaustManifoldBp: 4 * manifoldBp,
    exhaustDownstreamBp: 9 * pipeBp + 7 * mufflerBp,
    heatRetention: get(exman, "heatRetention", 1),
    equalLength: get<boolean>(exman, "equalLength", false) === true,
    twinScroll: get<boolean>(exman, "twinScroll", false) === true,
  } as Spec;

  // Fuel delivery
  if (isDiesel) {
    const stockMg = engine.stockInjectorMg ?? 50;
    const injector = get<number | string>(fuelSys, "injectorMg", "stock");
    spec.injectorMgMax = injector === "stock" ? stockMg : stockMg * (injector as number);
    spec.railBar = get(fuelSys, "railBar", 1800);
    const pumpMult = get<number | string>(fuelSys, "pumpLph", "stock");
    spec.pumpKgs = (engine.stockPumpLph * (pumpMult === "stock" ? 1 : (pumpMult as number)) * 0.84) / 3600;
    spec.e85Capable = false;
  } else {
    const injector = get<number | string>(fuelSys, "injectorCc", "stock");
    const cc = injector === "stock" ? engine.stockInjectorCc : (injector as number);
    const injectorsCount = isRotary ? (engine.rotors ?? 0) * 2 : engine.cylinders;
    spec.injectorCc = cc;
    spec.injectorKgsMax = ((((cc * injectorsCount * GAS_DENSITY) / 1000) / 60) * INJECTOR_DUTY_MAX);
    const pump = get<number | string>(fuelSys, "pumpLph", "stock");
    const lph = pump === "stock" ? engine.stockPumpLph : (pump as number);
    spec.pumpKgs = (lph * GAS_DENSITY) / 3600;
    spec.e85Capable = get<boolean>(fuelSys, "e85", false) === true;
  }

  // Ignition / starting
  spec.coilEnergy = get(ign, "coilEnergy", 1);
  spec.glowPreheat = get(ign, "preheat", 3);
  spec.coldIdle = get(ign, "coldIdle", 0);
  spec.knockResist = get(pistons, "knockResist", 0) + get(head, "knockResist", 0) + get(ign, "knockResist", 0);
  // Thermal-barrier piston coatings keep heat in the gas; better apex seals hold compression.
  spec.efficiencyMult = get(pistons, "efficiency", 1) * (1 + get(valves, "compressionBonus", 0));

  // Management
  spec.ecuTier = get(ecu, "tier", 0);
  spec.knockControl = get(ecu, "knockControl", 0.7);

  // Strength & limits. Factory-turbo engines ship with stronger internals (engine.strengthMult).
  const strengthKey = isDiesel ? "Diesel" : "Gasoline";
  const factory = engine.strengthMult ?? 1;
  spec.blockCapacity = RATING_BLOCK[strengthKey] * factory * get(block, "strength", 1) * get(bearings, "capStrength", 1);
  spec.gasketCapacity = RATING_GASKET[strengthKey] * factory * get(gasket, "clamp", 1);
  spec.pistonCapacity = RATING_PISTON[strengthKey] * factory * get(pistons, "strength", 1);
  spec.rodCapacity =
    RATING_ROD[strengthKey] * factory * Math.min(get(rods, "strength", 1), get(crank, "strength", 1) * 1.15);
  spec.bearingLoad = get(bearings, "loadCapacity", 1);
  spec.balance = get(crank, "balance", 1);
  spec.egtLimit = get(pistons, "egtLimit", isDiesel ? 800 : 980) + get(gasket, "heatTolerance", 0) * 3;
  spec.heatTolerance = get(gasket, "heatTolerance", 0);

  // Inertial rod stress scales with reciprocating mass * stroke * rpm^2.
  const strokeFactor = get(crank, "strokeMult", 1);
  spec.rodRpmLimit =
    engine.mechanicalLimit * get(rods, "rpmMult", 1) * get(crank, "rpmRating", 1) * Math.sqrt(1 / (recipMass * strokeFactor));
  const springDeficit = Math.max(0, get(cam, "springReq", 1) - get(valves, "springRate", 1));
  if (isRotary) {
    spec.valveFloatRpm = NO_LIMIT;
    spec.sealRpmLimit = engine.mechanicalLimit * get(valves, "floatMult", 1) * get(timing, "rpmLimitMult", 1) ** 0.5;
    spec.sealStrength = get(valves, "sealStrength", 1);
    spec.sealWear = get(timing, "sealWear", 1) * get(head, "sealWear", 1);
  } else {
    spec.valveFloatRpm =
      (engine.valveFloatRpm * get(valves, "floatMult", 1) * get(head, "maxRpmMult", 1) ** 0.3 * 0.92 ** springDeficit) /
      Math.sqrt(get(cam, "lift", 1));
    spec.sealRpmLimit = NO_LIMIT;
    spec.sealStrength = 1;
    spec.sealWear = 1;
  }
  spec.springDeficit = springDeficit;
  spec.timingRpmLimit = engine.mechanicalLimit * 1.08 * get(timing, "rpmLimitMult", 1);
  spec.gearWhine = get(timing, "gearWhine", 0);
  spec.valvetrainNoise = get(valves, "noise", 0);

  // Friction
  spec.frictionScale =
    engine.frictionScale *
    get(bearings, "frictionMult", 1) *
    get(valves, "frictionMult", 1) *
    get(timing, "frictionMult", 1) *
    get(oil, "windage", 1) *
    get(pistons, "ringFriction", 1) ** 0.5;

  // Thermal management
  spec.radiatorUA =
    engine.coolingUA *
    COOLING_SCALE *
    get(cooling, "radiator", 1) *
    get(block, "heatRejection", 1) *
    (1 - get(gasket, "coolingPenalty", 0));
  spec.fanCapacity = get(cooling, "fan", 1);
  spec.thermostat = get(cooling, "thermostat", 88);
  spec.oilCooler = get(oil, "oilCooler", 0);
  spec.oilPump = get(oil, "pumpCapacity", 1);
  spec.oilDemand = get(bearings, "oilDemand", 1);
  spec.coolantMass = 6.5 * displacement ** 0.7; // kJ/K (game-paced thermal mass)
  spec.oilMass = 3.5 * displacement ** 0.7;

  // Forced induction
  spec.turboConfig = turbo ? (turbo.config as string) : "NA";
  spec.turbos = [];
  if (turbo && turbo.config !== "NA") {
    for (const unit of turbo.turbos as TurboUnit[]) spec.turbos.push({ ...unit });
  }
  spec.isTurbo = spec.turboConfig !== "NA";
  spec.intercooler = {
    effectiveness: ic ? ic.effectiveness : 0,
    pressureDrop: ic ? ic.pressureDrop : 0.3,
    volume: ic ? ic.volume : 0.35,
    airToWater: ic ? (ic.airToWater ?? false) : false,
  };
  spec.wastegate = {
    capacity: wg ? wg.capacity : 0,
    spring: wg ? wg.spring : 999,
    solenoid: (wg ? (wg.solenoid ?? false) : false) && spec.ecuTier >= 1,
    external: wg ? (wg.external ?? false) : false,
    vented: wg ? (wg.vented ?? false) : false,
  };
  const bovKind: string = bov ? bov.kind : "None";
  spec.bov = { kind: bovKind, capacity: bov ? (bov.capacity ?? 0) : 0 };

  // Sound-relevant summary (consumed by the audio system)
  const soundDef = engine.sound;
  let family = soundDef.family;
  if (engine.architecture === "Boxer" && spec.equalLength && soundDef.equalLengthFamily) family = soundDef.equalLengthFamily;
  const sound: SoundSpec = {
    family,
    highCamFamily: soundDef.highCamFamily,
    exhaustGain: soundDef.exhaustGain,
    intakeGain: soundDef.intakeGain,
    mechGain: soundDef.mechGain,
    tone: soundDef.tone,
    popPropensity: soundDef.popPropensity * (1 + get(cam, "popBias", 0)),
    mufflerKind: muffler ? muffler.kind : "Open",
    mufflerAttenuation: muffler ? muffler.attenuation : 0,
    mufflerHighCut: muffler ? muffler.highCut : 16000,
    pipeDiameter: pipe ? pipe.diameter : 0,
    resonator: pipe ? (pipe.resonator ?? "None") : "None",
    catalyst: pipe ? (pipe.catalyst ?? "None") : "None",
    hasPiping: pipe !== undefined,
    hasMuffler: muffler !== undefined,
    intakeDb: intakeSoundDb,
    itb,
    bovKind,
    wastegateVented: spec.wastegate.vented,
    wastegateExternal: spec.wastegate.external,
    gearWhine: spec.gearWhine,
    valvetrainNoise: spec.valvetrainNoise + (springDeficit > 0 ? 0.1 : 0),
    idleLope: soundDef.idleLope + (1 - idleQuality) * 0.5,
    turboWhines: spec.turbos.map((u) => u.whine),
    exhaustLevel: 0,
    exhaustLinear: 1,
  };
  // Tail-pipe loudness in dB relative to an open pipe, before throttle and
  // load: muffler and resonator absorption, catalyst damping, the turbine
  // wheel(s) breaking up pulses, and pipe diameter (bigger = more boom).
  const resonatorDb = RESONATOR_DB[sound.resonator] ?? 0;
  const catalystDb = CATALYST_DB[sound.catalyst] ?? 0;
  const turbineDb = spec.turboConfig === "NA" ? 0 : spec.turboConfig === "Compound" ? 5 : 3;
  const diameterDb = pipe ? (sound.pipeDiameter - 2.5) * 1.2 : 3;
  sound.exhaustLevel = diameterDb - sound.mufflerAttenuation - resonatorDb - catalystDb - turbineDb;
  sound.exhaustLinear = 10 ** (sound.exhaustLevel / 20);
  spec.sound = sound;
  // How much of the exhaust noise escapes (0..1), used by pops too.
  spec.popAudibility = CATALYST_OPEN[sound.catalyst] ?? 1;

  // Build status
  const [ok, blockers] = Compatibility.canStart(engine, installed);
  spec.canStart = ok;
  spec.blockers = blockers;
  spec.warnings = Compatibility.warnings(engine, installed);
  const [done, total] = Compatibility.progress(engine, installed);
  spec.progressDone = done;
  spec.progressTotal = total;
  spec.stockBlock = installed.Block === "block_stock" || installed.Block === "rblock_stock";

  // Weight estimate (kg) for display and challenges.
  const baseWeight = (isDiesel ? 55 : 32) * displacement + 40;
  spec.weightKg = baseWeight * (0.85 + 0.15 * get(block, "massMult", 1)) + spec.turbos.length * 14;

  return spec;
}

/** Volumetric efficiency at an RPM for a given profile (pure function). */
export function veProfile(
  vePeak: number,
  peakRpm: number,
  widthLow: number,
  widthHigh: number,
  lowEndLoss: number,
  rpm: number,
): number {
  let g: number;
  if (rpm < peakRpm) {
    const x = (peakRpm - rpm) / widthLow;
    g = 1 - 0.36 * (1 - Math.exp(-x * x));
    g *= 1 - lowEndLoss * clamp((peakRpm - rpm) / peakRpm, 0, 1);
  } else {
    const x = (rpm - peakRpm) / widthHigh;
    g = Math.exp(-0.55 * x * x);
  }
  return vePeak * g;
}

/** Volumetric efficiency including variable cam switching. */
export function ve(spec: Spec, rpm: number, crossoverOverride?: number): number {
  const vc = spec.variableCam;
  if (vc) {
    const crossover = crossoverOverride ?? vc.crossover;
    const low = veProfile(vc.low.vePeak, vc.low.peakRpm, vc.low.widthLow, vc.low.widthHigh, spec.lowEndLoss, rpm);
    const high = veProfile(vc.high.vePeak, vc.high.peakRpm, vc.high.widthLow, vc.high.widthHigh, spec.lowEndLoss, rpm);
    const w = smoothstep(crossover - 60, crossover + 60, rpm);
    return low + (high - low) * w;
  }
  return veProfile(spec.vePeak, spec.flowPeakRpm, spec.veWidthLow, spec.veWidthHigh, spec.lowEndLoss, rpm);
}
