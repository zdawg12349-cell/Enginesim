// Procedural engine models, one slot at a time. Every builder reads the same
// layout (EngineGeometry) and plumbing plan (Plan), so parts from different
// slots line up without knowing about each other. The output is plain data
// (PartSpec); the renderer turns it into meshes.

import type { EngineDef } from "../data/engines";
import { PARTS, getPart } from "../data/parts";
import { fitsEngine } from "../sim/compatibility";
import * as B from "./builders/bottomEnd";
import { adapterPlate, L, Z, type Ctx } from "./builders/common";
import * as E from "./builders/exhaust";
import * as I from "./builders/induction";
import * as T from "./builders/topEnd";
import type { Layout } from "./engineGeometry";
import { CF, V3 } from "./math3d";
import * as P from "./parts";
import type { SlotBuild } from "./parts";
import type { PlanData } from "./plan";
import * as Pose from "./pose";

const X = V3.X;
const Y = V3.Y;

export const BUILDERS: Readonly<Record<string, (sb: SlotBuild, ctx: Ctx) => void>> = {
  Block: B.buildBlock,
  Crankshaft: B.buildCrank,
  MainBearings: B.buildBearings,
  ConnectingRods: B.buildRods,
  Pistons: B.buildPistons,
  HeadGasket: T.buildGasket,
  CylinderHead: T.buildHead,
  Camshaft: T.buildCams,
  Valvetrain: T.buildValvetrain,
  Timing: T.buildTiming,
  Lubrication: T.buildLubrication,
  IntakeManifold: I.buildIntake,
  AirIntake: I.buildAirIntake,
  FuelSystem: I.buildFuel,
  Ignition: I.buildIgnition,
  ECU: I.buildEcu,
  Cooling: I.buildCooling,
  ExhaustManifold: E.buildExhaustManifold,
  Turbo: E.buildTurbo,
  Intercooler: E.buildIntercooler,
  Wastegate: E.buildWastegate,
  BlowOff: E.buildBlowOff,
  ExhaustPiping: E.buildExhaustPiping,
  Muffler: E.buildMuffler,
};

/** Default exploded offsets (used when a builder does not set one). */
const EXPLODE_DEFAULT: Readonly<Record<string, V3>> = {
  Block: V3.zero,
  Crankshaft: Y.mul(-1.5),
  MainBearings: Y.mul(-2.1),
  ConnectingRods: Y.mul(-0.7).add(X.mul(1.3)),
  Pistons: X.mul(2.1).add(Y.mul(0.5)),
  HeadGasket: Y.mul(1.3),
};

/**
 * Slots whose geometry depends on the whole plumbing plan; they are rebuilt
 * together whenever any of them (or the plan) changes.
 */
export const PLUMBING: ReadonlySet<string> = new Set([
  "IntakeManifold",
  "AirIntake",
  "FuelSystem",
  "Ignition",
  "ExhaustManifold",
  "Turbo",
  "Intercooler",
  "Wastegate",
  "BlowOff",
  "ExhaustPiping",
  "Muffler",
  "Lubrication",
  "Cooling",
]);

/** Slots whose model reads another slot's part (head fasteners follow the gasket). */
export const DEPENDS: Readonly<Record<string, readonly string[]>> = {
  CylinderHead: ["HeadGasket"],
};

/**
 * Internal slots and the slots that hide them. Their moving parts only need
 * animating when a cover is missing or the cutaway/exploded view shows them.
 */
export const COVERED_BY: Readonly<Record<string, readonly string[]>> = {
  Crankshaft: ["Lubrication", "CylinderHead"],
  MainBearings: ["Lubrication"],
  ConnectingRods: ["Lubrication", "CylinderHead"],
  Pistons: ["Lubrication", "CylinderHead"],
  Camshaft: ["Timing"],
  Valvetrain: ["Timing"],
};
export const ROTARY_COVERED_BY: Readonly<Record<string, readonly string[]>> = {
  Crankshaft: ["CylinderHead"],
  MainBearings: ["CylinderHead"],
  ConnectingRods: ["CylinderHead"],
  Pistons: ["CylinderHead"],
  Valvetrain: ["CylinderHead"],
};

/** Key of everything the engine geometry depends on: a change rebuilds the whole model. */
export function geometryKey(g: Layout): string {
  return `${g.engineId}|${g.bore.toFixed(5)}|${g.stroke.toFixed(5)}|${g.rodLength.toFixed(5)}`;
}

const has = (o: Record<string, string>, k: string): boolean => Object.prototype.hasOwnProperty.call(o, k);

/** Which slots must be rebuilt (or removed) going from one installed map to another with the same geometry. */
export function slotsToRebuild(old: Record<string, string>, next: Record<string, string>): Set<string> {
  const changed = new Set<string>();
  for (const slot of Object.keys(next)) if (!has(old, slot) || old[slot] !== next[slot]) changed.add(slot);
  for (const slot of Object.keys(old)) if (!has(next, slot)) changed.add(slot);
  const out = new Set<string>();
  let plumbing = false;
  for (const slot of changed) {
    out.add(slot);
    if (PLUMBING.has(slot)) plumbing = true;
  }
  if (plumbing) {
    for (const slot of PLUMBING) if (has(next, slot) || has(old, slot)) out.add(slot);
  }
  for (const [slot, deps] of Object.entries(DEPENDS)) {
    for (const dep of deps) if (changed.has(dep) && (has(next, slot) || has(old, slot))) out.add(slot);
  }
  return out;
}

/** Builds one slot's parts. */
export function buildSlot(
  engine: EngineDef,
  layout: Layout,
  plan: PlanData,
  installed: Record<string, string>,
  slot: string,
  partId: string,
): SlotBuild {
  const sb = P.newSlot(slot, partId);
  const part = getPart(partId);
  const builder = Object.prototype.hasOwnProperty.call(BUILDERS, slot) ? BUILDERS[slot] : undefined;
  if (part && builder) builder(sb, { engine, g: layout, plan, part, installed });
  if (sb.explode.equals(V3.zero) && Object.prototype.hasOwnProperty.call(EXPLODE_DEFAULT, slot)) {
    sb.explode = EXPLODE_DEFAULT[slot];
  }
  // Pistons, rods and rotors are placed purely by the kinematics, so their
  // `home` is their crank-angle-0 pose. Every moving part starts posed at
  // crank angle 0 (valves of other cylinders may be open there).
  for (const mover of sb.movers) {
    if (mover.kind === "piston" || mover.kind === "rod" || mover.kind === "rotor") {
      sb.home.set(mover.part, Pose.rest(layout, mover, CF.identity));
    }
    mover.part.cf = Pose.rest(layout, mover, sb.home.get(mover.part) as CF);
  }
  sb.explode = sb.explode.mul(plan.scale);
  return sb;
}

/** Stand adapter (not a part slot): plate on the rear face and arms to the stand's mount head. */
export function buildAdapter(layout: Layout, plan: PlanData, mountFaceZ: number): SlotBuild {
  const sb = P.newSlot("StandAdapter", "adapter");
  const [w, h, zPlate] = adapterPlate(layout, plan);
  P.box(sb, new V3(w, h, 0.06), CF.at(0, 0, zPlate), L.darkSteel, { name: "AdapterPlate" });
  const reach = mountFaceZ - zPlate;
  for (const sx of [-1, 1]) {
    for (const sy of [-1, 1]) {
      const from = new V3(sx * w * 0.42, sy * h * 0.42, zPlate);
      const to = new V3(sx * 0.3, sy * 0.3, mountFaceZ);
      P.pipe(sb, [from, to], 0.1, L.darkSteel, { name: "AdapterArm" });
    }
  }
  if (reach > 0.05) P.cyl(sb, new V3(0, 0, mountFaceZ - 0.05), Z, 0.1, 0.9, L.darkSteel, { name: "AdapterHub" });
  return sb;
}

/** Every part id that can be installed in a slot on this engine. */
export function slotOptions(engine: EngineDef, slot: string): string[] {
  return PARTS.filter((p) => p.slot === slot && fitsEngine(p, engine)[0]).map((p) => p.id);
}
