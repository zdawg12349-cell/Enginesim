// Every installable component option, grouped by slot.
//
// fits        which engines the part physically fits:
//               "All" | "Gas" (gasoline piston + rotary) | "PistonGas" | "Piston"
//               (gasoline + diesel piston engines) | "Diesel" | "Rotary"
// engines     optional whitelist of engine ids (engine-specific parts)
// minCylinders optional minimum cylinder count (piston engines)
// fitment     "Engine": sized to one engine (ownership is per engine)
//             "Universal": bolt-on that can be reused across engines
// pricing     "PerCylinder" (scaled by cylinder/rotor count), "PerEngine"
//             (scaled by the engine's partPriceMultiplier) or "Flat"
// mods        simulation modifiers, interpreted per slot in sim/buildModel
// tags        capabilities other parts can require (e.g. ITBReady)
// requires    hard requirements checked by sim/compatibility

import raw from "./generated/parts.json";
import type { EngineDef } from "./engines";

// eslint-disable-next-line @typescript-eslint/no-explicit-any
export type Mods = Record<string, any>;

export interface TurboUnit {
  flowMax: number;
  prMax: number;
  effPeak: number;
  turbineCap: number;
  inertia: number;
  bearing: string;
  maxRpm: number;
  whine: string;
  vgt?: boolean;
  stage?: string;
}

export interface PartRequires {
  headTier?: number;
  naturallyAspirated?: boolean;
  tag?: string;
  twinCapable?: boolean;
}

export interface PartDef {
  id: string;
  slot: string;
  name: string;
  description: string;
  price: number;
  pricing: "PerCylinder" | "PerEngine" | "Flat";
  fits: string;
  fitment: "Engine" | "Universal";
  tier: number;
  engines?: string[];
  minCylinders?: number;
  pros: string[];
  cons: string[];
  mods: Mods;
  tags?: Record<string, boolean>;
  requires?: PartRequires;
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  visual: Record<string, any>;
}

function asArray<T>(x: unknown): T[] {
  return Array.isArray(x) ? (x as T[]) : [];
}

function normaliseMods(m: Mods): Mods {
  if (m && "turbos" in m) return { ...m, turbos: asArray<TurboUnit>(m.turbos) };
  return m ?? {};
}

export const PARTS: readonly PartDef[] = (raw as unknown as PartDef[]).map((p) => ({
  ...p,
  pros: asArray<string>(p.pros),
  cons: asArray<string>(p.cons),
  engines: p.engines ? asArray<string>(p.engines) : undefined,
  mods: normaliseMods(p.mods),
  visual: p.visual && !Array.isArray(p.visual) ? p.visual : {},
}));

export const PART_BY_ID: Readonly<Record<string, PartDef>> = Object.fromEntries(PARTS.map((p) => [p.id, p]));

export const PARTS_BY_SLOT: Readonly<Record<string, readonly PartDef[]>> = (() => {
  const out: Record<string, PartDef[]> = {};
  for (const p of PARTS) (out[p.slot] ??= []).push(p);
  return out;
})();

export function getPart(id: unknown): PartDef | undefined {
  if (typeof id !== "string" || !Object.prototype.hasOwnProperty.call(PART_BY_ID, id)) return undefined;
  return PART_BY_ID[id];
}

/** Price of a part for a specific engine. */
export function priceFor(part: PartDef, engine: EngineDef): number {
  let price = part.price;
  if (part.pricing === "PerCylinder") {
    const count = engine.architecture === "Rotary" ? (engine.rotors ?? 0) * 2 : engine.cylinders;
    price = (price * count) / 4;
  } else if (part.pricing === "PerEngine") {
    price = price * (engine.partPriceMultiplier ?? 1);
  }
  return Math.floor(price / 10 + 0.5) * 10;
}

/**
 * Ownership key: engine-specific parts are owned per engine; universal
 * bolt-ons are owned once and usable on every compatible engine.
 */
export function ownershipKey(part: PartDef, engineId: string): string {
  if (part.fitment === "Universal") return part.id + "|*";
  return part.id + "|" + engineId;
}
