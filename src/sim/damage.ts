// Deterministic component damage and live warnings.
//
// Nothing here is random. Every damage mechanism is a rate (health points per
// second) computed from the operating state, so the same build, tune and
// driving always produce the same result, and every failure carries the cause
// that produced it. Health is 0..100 per component (keyed by part slot so the
// repair UI can point at the exact part). Wear accumulates very slowly and is
// removed by a rebuild.

import type { EngineDef } from "../data/engines";
import { SLOT_BY_KEY, slotDisplayName } from "../data/slots";
import { clamp, isFiniteNumber } from "../util/math";
import type { Spec } from "./buildModel";

export const COMPONENTS = [
  "Block",
  "Crankshaft",
  "MainBearings",
  "ConnectingRods",
  "Pistons",
  "CylinderHead",
  "HeadGasket",
  "Valvetrain",
  "Timing",
  "Turbo",
] as const;

export type Component = (typeof COMPONENTS)[number];
export type Health = Record<string, number>;

// Thresholds shared with the warning system and the UI.
export const COOLANT_DAMAGE_C = 115;
export const COOLANT_SEVERE_C = 125;
export const OIL_DAMAGE_C = 140;
export const TURBO_EGT_LIMIT_C = 1050;

export function newHealth(): Health {
  const health: Health = {};
  for (const key of COMPONENTS) health[key] = 100;
  return health;
}

/** Sanitises stored health (load path). */
export function sanitizeHealth(stored: unknown): Health {
  const health = newHealth();
  if (stored && typeof stored === "object") {
    const s = stored as Record<string, unknown>;
    for (const key of COMPONENTS) {
      const v = s[key];
      if (isFiniteNumber(v)) health[key] = clamp(v, 0, 100);
    }
  }
  return health;
}

export function componentName(engine: EngineDef, key: string): string {
  if (key === "Turbo") return "Turbocharger";
  const slot = SLOT_BY_KEY[key];
  return slot ? slotDisplayName(slot, engine) : key;
}

/** The parts of the simulation state that damage reads and writes. */
export interface DamageTarget {
  spec: Spec;
  health: Health;
  wear: number;
  damageCause: Record<string, string>;
  damageRate: Record<string, number>;
  damageCauseRate: Record<string, number>;
}

/** Operating context computed by the simulation step. */
export interface DamageContext {
  rpm: number;
  specificTorque: number; // indicated Nm/L
  timingOverMbt: number; // deg
  knock: number; // 0..3
  coolant: number;
  oilTemp: number;
  oilPressure: number;
  oilRequired: number;
  egt: number;
  lambda: number;
  load: number;
  turboSpeed: number; // fastest unit fraction
  surge: number; // 0..1
  antiLag: boolean;
  airFiltered: boolean;
  filtration: number; // wear multiplier
}

const int = (x: number) => Math.floor(x);
const f1 = (x: number) => x.toFixed(1);
const f2 = (x: number) => x.toFixed(2);

/**
 * Applies damage for dt seconds. Returns the failed component key and the
 * failure message when a component reaches zero health.
 */
export function step(sim: DamageTarget, ctx: DamageContext, dt: number): [string, string] | undefined {
  const spec = sim.spec;
  const engine = spec.engine;
  const health = sim.health;
  const causes = sim.damageCause;
  const rates = sim.damageRate;
  for (const key of COMPONENTS) rates[key] = 0;
  const hit = (key: Component, rate: number, cause: string) => {
    if (!(rate > 0)) return;
    rates[key] += rate;
    // Remember the dominant cause for this component.
    const best = sim.damageCauseRate[key] ?? 0;
    if (rate >= best * 0.8) {
      causes[key] = cause;
      sim.damageCauseRate[key] = rate;
    }
  };

  const rpm = ctx.rpm;
  const isRotary = spec.isRotary;
  const isDiesel = spec.isDiesel;

  // 1. Cylinder pressure vs. structural capacity (specific indicated torque).
  // Advance past best-torque timing raises peak pressure for the same torque.
  const stress = ctx.specificTorque * (1 + 0.025 * Math.max(0, ctx.timingOverMbt)) * (1 + 0.15 * ctx.knock);
  const overload = (capacity: number) => {
    const ratio = stress / capacity;
    if (ratio <= 1) return 0;
    const over = ratio - 1;
    return 40 * over * over + (ratio > 1.45 ? 60 : 0);
  };
  const pressureText = `cylinder pressure (${int(stress)} Nm/L) exceeded what the part is rated for`;
  hit("Block", overload(spec.blockCapacity), pressureText + ` (${int(spec.blockCapacity)} Nm/L)`);
  hit("HeadGasket", overload(spec.gasketCapacity), pressureText + ` (${int(spec.gasketCapacity)} Nm/L)`);
  hit("Pistons", overload(spec.pistonCapacity), pressureText + ` (${int(spec.pistonCapacity)} Nm/L)`);
  hit("ConnectingRods", overload(spec.rodCapacity), pressureText + ` (${int(spec.rodCapacity)} Nm/L)`);

  // 2. Detonation (knock).
  if (ctx.knock > 0) {
    const k = ctx.knock;
    const rate = 6 * k * k * clamp(ctx.load, 0.3, 2.5);
    if (isRotary) {
      hit("Valvetrain", (rate * 1.5) / spec.sealStrength, "sustained detonation (knock) cracked the apex seals");
    } else {
      hit("Pistons", rate, "sustained detonation (knock) eroded the piston crowns");
      hit("HeadGasket", rate * 0.35, "detonation shock loads hammered the head gasket");
    }
  }

  // 3. Over-revving the bottom end.
  if (rpm > spec.rodRpmLimit) {
    const over = rpm / spec.rodRpmLimit - 1;
    const text = `the engine ran at ${int(rpm)} RPM, beyond the bottom end's safe limit of ${int(spec.rodRpmLimit)} RPM`;
    hit("ConnectingRods", 220 * over, text);
    hit("MainBearings", (120 * over) / spec.bearingLoad, text);
    hit("Crankshaft", (60 * over) / spec.balance, text);
  }

  // 4. Valve float (piston engines) or apex-seal speed limit (rotary).
  if (isRotary) {
    if (rpm > spec.sealRpmLimit) {
      const over = rpm / spec.sealRpmLimit - 1;
      hit(
        "Valvetrain",
        (180 * over) / spec.sealStrength,
        `apex seals chattered at ${int(rpm)} RPM (seal limit ${int(spec.sealRpmLimit)} RPM)`,
      );
    }
  } else if (rpm > spec.valveFloatRpm) {
    const over = rpm / spec.valveFloatRpm - 1;
    hit(
      "Valvetrain",
      150 * over,
      `valve float at ${int(rpm)} RPM (springs control the valves to ${int(spec.valveFloatRpm)} RPM)`,
    );
    if (over > 0.06) {
      // Severe float: valves meet pistons.
      const severe = `severe valve float at ${int(rpm)} RPM let the valves strike the pistons (springs rated to ${int(spec.valveFloatRpm)} RPM)`;
      hit("Valvetrain", 80, severe);
      hit("Pistons", 50, severe);
      hit("CylinderHead", 30, severe);
    }
  }

  // 5. Timing drive.
  if (rpm > spec.timingRpmLimit) {
    const over = rpm / spec.timingRpmLimit - 1;
    hit("Timing", 150 * over, `the timing drive was run to ${int(rpm)} RPM (rated ${int(spec.timingRpmLimit)} RPM)`);
  }

  // 6. Overheating.
  if (ctx.coolant > COOLANT_DAMAGE_C) {
    const over = ctx.coolant - COOLANT_DAMAGE_C;
    const text = `the engine overheated (coolant ${int(ctx.coolant)} C)`;
    const tolerance = 1 + 0.15 * spec.heatTolerance;
    hit("HeadGasket", (0.35 * over) / tolerance, text);
    hit("CylinderHead", 0.2 * over, text);
    if (ctx.coolant > COOLANT_SEVERE_C) {
      hit("Block", 0.25 * (ctx.coolant - COOLANT_SEVERE_C), text);
      hit("Pistons", 0.3 * (ctx.coolant - COOLANT_SEVERE_C), "pistons scuffed in overheated bores");
    }
  }
  if (ctx.oilTemp > OIL_DAMAGE_C) {
    hit(
      "MainBearings",
      0.4 * (ctx.oilTemp - OIL_DAMAGE_C),
      `oil overheated (${int(ctx.oilTemp)} C) and lost its film strength`,
    );
  }

  // 7. Oil starvation. A 5% margin matches the low-oil-pressure warning
  // threshold, so damage never starts before the warning is shown.
  if (rpm > 300 && ctx.oilPressure < ctx.oilRequired * 0.95) {
    const deficit = (ctx.oilRequired * 0.95 - ctx.oilPressure) / ctx.oilRequired;
    const text = `oil pressure was ${f1(ctx.oilPressure)} bar where ${f1(ctx.oilRequired)} bar was needed`;
    hit("MainBearings", 30 * deficit, text);
    hit("ConnectingRods", 18 * deficit, text);
    hit("Crankshaft", 6 * deficit, text);
  }

  // 8. Exhaust gas temperature.
  if (ctx.egt > spec.egtLimit) {
    const over = ctx.egt - spec.egtLimit;
    const text = `exhaust gas temperature reached ${int(ctx.egt)} C (limit ${int(spec.egtLimit)} C)`;
    if (isRotary) {
      hit("Valvetrain", 0.05 * over, text);
    } else {
      hit("Pistons", 0.06 * over, text);
      hit("CylinderHead", 0.02 * over, text);
    }
  }
  if (spec.isTurbo && ctx.egt > TURBO_EGT_LIMIT_C) {
    hit("Turbo", 0.05 * (ctx.egt - TURBO_EGT_LIMIT_C), `turbine inlet temperature reached ${int(ctx.egt)} C`);
  }

  // 9. Lean running under load (gasoline).
  if (!isDiesel && ctx.load > 0.85 && ctx.lambda > 1.05 && ctx.lambda < 5) {
    hit("Pistons", 9 * (ctx.lambda - 1.05) * ctx.load, `the mixture ran lean (lambda ${f2(ctx.lambda)}) under load`);
  }

  // 10. Turbocharger.
  if (spec.isTurbo) {
    if (ctx.turboSpeed > 1)
      hit(
        "Turbo",
        320 * (ctx.turboSpeed - 1),
        `the turbo over-sped to ${int(ctx.turboSpeed * 100)}% of its rated shaft speed`,
      );
    if (ctx.surge > 0.05) hit("Turbo", 0.6 * ctx.surge, "repeated compressor surge hammered the thrust bearing");
    if (ctx.antiLag) hit("Turbo", 0.05, "anti-lag combustion in the exhaust manifold");
  }

  // Apply damage and slow wear.
  let failedKey: string | undefined;
  for (const key of COMPONENTS) {
    const rate = rates[key];
    if (rate > 0) {
      health[key] = Math.max(0, health[key] - rate * dt);
      if (health[key] <= 0 && failedKey === undefined) failedKey = key;
    }
    // Let the remembered cause rate decay so newer causes can take over.
    const cr = sim.damageCauseRate[key];
    if (cr !== undefined) sim.damageCauseRate[key] = cr * Math.exp(-dt / 4);
  }
  if (rpm > 200) {
    const r = rpm / engine.redline;
    const wearRate = 4e-4 * r * r * (0.3 + clamp(ctx.load, 0, 2)) * ctx.filtration * (1 + ctx.knock);
    sim.wear = Math.min(100, sim.wear + wearRate * dt);
  }
  if (failedKey !== undefined) {
    const message = `${componentName(engine, failedKey)} failure: ${causes[failedKey] ?? "it was pushed beyond its limits"}.`;
    return [failedKey, message];
  }
  return undefined;
}

export interface WarningDef {
  severity: number;
  text: string;
}

export const WARNINGS: Record<string, WarningDef> = {
  OverTemp: {
    severity: 2,
    text: "Engine temperature is too high. Cooling performance is insufficient for the current load.",
  },
  OilTemp: { severity: 2, text: "Oil temperature is too high. Fit an oil cooler or reduce sustained load." },
  OilPressure: { severity: 3, text: "Oil pressure is too low for this RPM. Upgrade the oil pump or let the oil cool." },
  Knock: { severity: 3, text: "Knock detected. Current tuning is too aggressive for this configuration." },
  KnockRetard: { severity: 1, text: "Knock control is pulling ignition timing to protect the engine." },
  Lean: {
    severity: 3,
    text: "Air-fuel mixture is dangerously lean under load. Add fuel or upgrade the fuel system.",
  },
  FuelLimit: { severity: 2, text: "Injectors are at maximum duty cycle: fuel delivery cannot keep up with airflow." },
  Egt: { severity: 2, text: "Exhaust gas temperature is excessive. Richen the mixture or reduce ignition retard." },
  Overboost: { severity: 2, text: "Boost exceeded the overboost limit: the ECU cut fuel to protect the engine." },
  BoostCreep: { severity: 1, text: "Boost creep: the wastegate cannot bypass enough exhaust flow to hold the target." },
  TurboOverspeed: { severity: 3, text: "Turbocharger overspeed: the compressor is being pushed past its map." },
  Surge: { severity: 1, text: "Compressor surge on lift-off. A blow-off valve would protect the turbo." },
  ValveFloat: { severity: 3, text: "Valve float: the valve springs cannot control the valves at this RPM." },
  SealSpeed: { severity: 3, text: "Apex seals are beyond their safe speed." },
  RodStress: { severity: 3, text: "Connecting rods are beyond their safe RPM limit." },
  TimingStress: { severity: 2, text: "The timing drive is beyond its rated RPM." },
  CylinderPressure: {
    severity: 3,
    text: "Cylinder pressure exceeds what the block, gasket, pistons or rods are built for.",
  },
  SparkBlowout: { severity: 2, text: "Ignition is misfiring under boost. A stronger ignition system is needed." },
  Smoke: { severity: 1, text: "Heavy smoke: fuelling is at the smoke limit for the available air." },
  Cold: { severity: 1, text: "Engine is cold. Avoid high RPM and load until it reaches operating temperature." },
  FuelIncompatible: {
    severity: 3,
    text: "E85 requires flex-fuel compatible injectors: the engine is running extremely lean.",
  },
  Damaged: { severity: 2, text: "A component is damaged. Repair it before pushing the engine." },
};
