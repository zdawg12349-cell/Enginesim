// The 24 installation categories. Each slot has:
//   key            stable identifier used in save data
//   name           display name for piston engines
//   names          architecture/fuel specific display names (rotary, diesel)
//   prerequisites  slots that must already be installed (assembly order)
//   requirement    when the slot must be filled before the engine can start:
//                    "Always"           always required
//                    "Optional"         engine runs without it (with consequences)
//                    "TurboRequired"    n/a when naturally aspirated, else required
//                    "TurboGasOptional" n/a when NA or diesel, else optional
//   group          checklist grouping
//   paintZone      which paint zone recolours this slot's visuals (if any)

import raw from "./generated/slots.json";
import type { EngineDef } from "./engines";

export type Requirement = "Always" | "Optional" | "TurboRequired" | "TurboGasOptional";

export interface SlotDef {
  index: number;
  key: string;
  name: string;
  names: { Rotary?: string; Diesel?: string };
  description: string;
  prerequisites: string[];
  dieselPrerequisites?: string[];
  requirement: Requirement;
  group: string;
  paintZone?: string;
}

function asArray<T>(x: unknown): T[] {
  return Array.isArray(x) ? (x as T[]) : [];
}

export const SLOTS: readonly SlotDef[] = (raw as unknown as SlotDef[]).map((s) => ({
  ...s,
  names: s.names ?? {},
  prerequisites: asArray<string>(s.prerequisites),
  dieselPrerequisites: s.dieselPrerequisites ? asArray<string>(s.dieselPrerequisites) : undefined,
}));

export const SLOT_COUNT = SLOTS.length;
export const SLOT_BY_KEY: Readonly<Record<string, SlotDef>> = Object.fromEntries(SLOTS.map((s) => [s.key, s]));
export const SLOT_KEYS: readonly string[] = SLOTS.map((s) => s.key);

export function isSlotKey(x: unknown): x is string {
  return typeof x === "string" && Object.prototype.hasOwnProperty.call(SLOT_BY_KEY, x);
}

/** Display name of a slot for a given engine definition. */
export function slotDisplayName(slot: SlotDef, engine?: EngineDef): string {
  if (engine) {
    if (engine.architecture === "Rotary" && slot.names.Rotary) return slot.names.Rotary;
    if (engine.fuel === "Diesel" && slot.names.Diesel) return slot.names.Diesel;
  }
  return slot.name;
}

export function prerequisitesFor(slot: SlotDef, engine?: EngineDef): string[] {
  if (engine && engine.fuel === "Diesel" && slot.dieselPrerequisites) return slot.dieselPrerequisites;
  return slot.prerequisites;
}
