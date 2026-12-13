// Part compatibility, assembly order and build completeness.
// Used identically by the game rules (authoritative) and the UI (hints).

import type { EngineDef } from "../data/engines";
import { PART_BY_ID, PARTS_BY_SLOT, type PartDef } from "../data/parts";
import { SLOTS, SLOT_BY_KEY, prerequisitesFor, slotDisplayName } from "../data/slots";

export type Installed = Record<string, string>;
export type RequirementState = "Required" | "Optional" | "NotApplicable";
export type SlotStatus = "Installed" | "Missing" | "Ready" | "Blocked" | "NotRequired" | "Incompatible";
export type Check = [true, undefined] | [false, string];

const OK: Check = [true, undefined];
const TURBO_ONLY_SLOTS = new Set(["Intercooler", "Wastegate", "BlowOff"]);

function has(installed: Installed, key: string): boolean {
  return Object.prototype.hasOwnProperty.call(installed, key) && typeof installed[key] === "string";
}

function partOf(installed: Installed, slotKey: string): PartDef | undefined {
  if (!has(installed, slotKey)) return undefined;
  return PART_BY_ID[installed[slotKey]];
}

function without(installed: Installed, slotKey: string): Installed {
  const others = { ...installed };
  delete others[slotKey];
  return others;
}

/** True when the engine can physically carry two parallel turbos. */
export function isTwinCapable(engine: EngineDef): boolean {
  if (engine.architecture === "V" || engine.architecture === "Boxer" || engine.architecture === "Rotary") return true;
  return engine.cylinders >= 6;
}

export function turboConfig(installed: Installed): string {
  const turbo = partOf(installed, "Turbo");
  if (!turbo) return "NA";
  return turbo.mods.config as string;
}

export function isTurbocharged(installed: Installed): boolean {
  return turboConfig(installed) !== "NA";
}

/** Whether a slot is required, optional or not applicable given the current build. */
export function requirementState(engine: EngineDef, installed: Installed, slotKey: string): RequirementState {
  const slot = SLOT_BY_KEY[slotKey];
  const req = slot.requirement;
  if (req === "Always") return "Required";
  if (req === "Optional") return "Optional";
  if (!isTurbocharged(installed)) return "NotApplicable";
  if (req === "TurboRequired") return "Required";
  // TurboGasOptional: diesels have no throttle plate, so no bypass valve.
  if (engine.fuel === "Diesel") return "NotApplicable";
  return "Optional";
}

/** Does a part physically fit this engine at all (ignoring other parts)? */
export function fitsEngine(part: PartDef, engine: EngineDef): Check {
  const fits = part.fits;
  const isRotary = engine.architecture === "Rotary";
  const isDiesel = engine.fuel === "Diesel";
  const isGasoline = !isDiesel;
  if (fits === "Rotary" && !isRotary) return [false, "Rotary-engine component: this engine uses pistons, not rotors."];
  if (fits === "Diesel" && !isDiesel) return [false, "Diesel-specific component: it cannot be used on a gasoline engine."];
  if (fits === "Gas" && !isGasoline)
    return [false, "Gasoline-only component: diesel engines need compression-ignition parts."];
  if (fits === "PistonGas" && (isDiesel || isRotary)) {
    if (isRotary) return [false, "Piston-engine component: a rotary has no pistons, valves or cylinders."];
    return [false, "Gasoline piston-engine component: not suitable for a diesel."];
  }
  if (fits === "Piston" && isRotary)
    return [false, "Piston-engine component: a rotary has no pistons, valves or cylinders."];
  if (part.engines && !part.engines.includes(engine.id))
    return [false, "Engine-specific component designed for a different engine."];
  if (part.minCylinders !== undefined && (isRotary || engine.cylinders < part.minCylinders))
    return [false, `Needs an engine with at least ${part.minCylinders} cylinders.`];
  if (part.requires?.twinCapable && !isTwinCapable(engine))
    return [false, "There is no room for two parallel turbos on this engine layout."];
  return OK;
}

function headSupportsItb(engine: EngineDef, installed: Installed): boolean {
  if (engine.itbReadyHead) return true;
  const head = partOf(installed, "CylinderHead");
  return head !== undefined && head.tags?.ITBReady === true;
}

function mountName(need: string): string {
  if (need === "Single") return "single-turbo";
  if (need === "Twin") return "twin-turbo";
  return "compound";
}

/**
 * Interaction rules between a candidate part and the parts already installed.
 * `installed` must NOT contain the slot being replaced.
 */
function interactionCheck(engine: EngineDef, installed: Installed, part: PartDef): Check {
  const slot = part.slot;
  const config = turboConfig(installed);

  if (slot === "Camshaft") {
    const head = partOf(installed, "CylinderHead");
    const need = part.mods.headTier ?? 1;
    if (head && (head.mods.camTier ?? 2) < need)
      return [false, "This cylinder head cannot clear these cam lobes. Upgrade the cylinder head first."];
  } else if (slot === "CylinderHead") {
    const cam = partOf(installed, "Camshaft");
    if (cam && (part.mods.camTier ?? 2) < (cam.mods.headTier ?? 1))
      return [false, "The installed camshafts need a higher-flowing head than this one."];
    const intake = partOf(installed, "IntakeManifold");
    if (intake && intake.mods.itb && !engine.itbReadyHead && !part.tags?.ITBReady)
      return [false, "Individual throttle bodies are installed and need an ITB-ready head."];
  } else if (slot === "IntakeManifold") {
    if (part.mods.itb) {
      if (!headSupportsItb(engine, installed))
        return [false, "Individual throttle bodies need an ITB-ready cylinder head (big-valve or race head)."];
      if (has(installed, "Turbo") && config !== "NA")
        return [false, "Individual throttle bodies are for naturally aspirated builds only."];
    }
    const stacks = partOf(installed, "AirIntake");
    if (stacks && stacks.requires?.tag === "ITB" && !part.mods.itb)
      return [false, "Velocity stacks are installed; they only fit individual throttle bodies."];
  } else if (slot === "AirIntake") {
    if (part.requires?.tag === "ITB") {
      const intake = partOf(installed, "IntakeManifold");
      if (!(intake && intake.mods.itb)) return [false, "Velocity stacks bolt onto individual throttle bodies only."];
    }
  } else if (slot === "ExhaustManifold") {
    const turbo = partOf(installed, "Turbo");
    if (turbo) {
      const need = turbo.mods.config === "NA" ? "None" : turbo.mods.config;
      if (part.mods.mount !== need)
        return [false, `The installed turbo arrangement (${turbo.mods.config}) cannot mount to this manifold.`];
    }
  } else if (slot === "Turbo") {
    const manifold = partOf(installed, "ExhaustManifold");
    const cfg = part.mods.config as string;
    const need = cfg === "NA" ? "None" : cfg;
    if (manifold && manifold.mods.mount !== need) {
      if (cfg === "NA")
        return [
          false,
          "A turbo manifold has no exhaust outlet without a turbocharger. Fit naturally aspirated headers.",
        ];
      const installedKind =
        manifold.mods.mount === "None"
          ? "a naturally aspirated header"
          : "a " + String(manifold.mods.mount).toLowerCase() + " turbo type";
      return [false, `${part.name} needs a ${mountName(need)} exhaust manifold; the installed manifold is ${installedKind}.`];
    }
    const intake = partOf(installed, "IntakeManifold");
    if (cfg !== "NA" && intake && intake.mods.itb)
      return [false, "Individual throttle bodies cannot be turbocharged. Fit a plenum intake first."];
    if (cfg === "NA") {
      for (const key of TURBO_ONLY_SLOTS) {
        if (has(installed, key))
          return [false, "Remove the intercooler, wastegate and blow-off valve before going naturally aspirated."];
      }
    }
  }

  if (TURBO_ONLY_SLOTS.has(slot)) {
    if (config === "NA")
      return [false, "This component only applies to turbocharged builds. Install a turbocharger first."];
    if (slot === "BlowOff" && engine.fuel === "Diesel")
      return [false, "Diesels have no throttle plate, so there is no trapped boost to release."];
  }
  return OK;
}

/** Full install check. */
export function checkInstall(engine: EngineDef, installed: Installed, slotKey: string, partId: string): Check {
  const slot = SLOT_BY_KEY[slotKey];
  if (!slot) return [false, "Unknown slot."];
  const part = PART_BY_ID[partId];
  if (!part) return [false, "Unknown part."];
  if (part.slot !== slotKey) return [false, "That part does not belong in this slot."];
  const fits = fitsEngine(part, engine);
  if (!fits[0]) return fits;
  for (const prereq of prerequisitesFor(slot, engine)) {
    if (!has(installed, prereq)) {
      // Turbo-only prerequisites are satisfied implicitly when they do not apply.
      if (requirementState(engine, installed, prereq) !== "NotApplicable")
        return [false, "Install the " + slotDisplayName(SLOT_BY_KEY[prereq], engine) + " first."];
    }
  }
  return interactionCheck(engine, without(installed, slotKey), part);
}

/** Slots whose prerequisites include `slotKey` and are currently installed. */
export function dependents(engine: EngineDef, installed: Installed, slotKey: string): string[] {
  const out: string[] = [];
  for (const slot of SLOTS) {
    if (has(installed, slot.key) && prerequisitesFor(slot, engine).includes(slotKey)) out.push(slot.key);
  }
  return out;
}

export function checkRemove(engine: EngineDef, installed: Installed, slotKey: string): Check {
  if (!has(installed, slotKey)) return [false, "Nothing is installed in that slot."];
  // The bare block is the engine itself; it can be swapped but not removed.
  if (slotKey === "Block") return [false, "The block is the foundation of the build. Replace it instead of removing it."];
  const deps = dependents(engine, installed, slotKey);
  if (deps.length > 0) {
    return [false, "Remove first: " + deps.map((k) => slotDisplayName(SLOT_BY_KEY[k], engine)).join(", ")];
  }
  return OK;
}

export interface Problem {
  slot: string;
  reason: string;
}

/** Re-validates every installed part against the rest of the build (in slot order). */
export function validateBuild(engine: EngineDef, installed: Installed): Problem[] {
  const problems: Problem[] = [];
  const keys = Object.keys(installed).sort((a, b) => (SLOT_BY_KEY[a]?.index ?? 99) - (SLOT_BY_KEY[b]?.index ?? 99));
  for (const slotKey of keys) {
    const part = PART_BY_ID[installed[slotKey]];
    if (!part || part.slot !== slotKey) {
      problems.push({ slot: slotKey, reason: "Unknown component." });
      continue;
    }
    const fits = fitsEngine(part, engine);
    if (!fits[0]) {
      problems.push({ slot: slotKey, reason: fits[1] });
      continue;
    }
    const ok = interactionCheck(engine, without(installed, slotKey), part);
    if (!ok[0]) problems.push({ slot: slotKey, reason: ok[1] });
  }
  return problems;
}

/** Can the engine be started? Returns ok and human-readable blockers. */
export function canStart(engine: EngineDef, installed: Installed): [boolean, string[]] {
  const blockers: string[] = [];
  for (const slot of SLOTS) {
    if (requirementState(engine, installed, slot.key) === "Required" && !has(installed, slot.key))
      blockers.push("Missing: " + slotDisplayName(slot, engine));
  }
  for (const problem of validateBuild(engine, installed)) {
    const slot = SLOT_BY_KEY[problem.slot];
    blockers.push((slot ? slotDisplayName(slot, engine) : problem.slot) + ": " + problem.reason);
  }
  return [blockers.length === 0, blockers];
}

/** Assembly progress over the slots that currently apply: [done, total]. */
export function progress(engine: EngineDef, installed: Installed): [number, number] {
  let done = 0;
  let total = 0;
  for (const slot of SLOTS) {
    if (requirementState(engine, installed, slot.key) !== "NotApplicable") {
      total += 1;
      if (has(installed, slot.key)) done += 1;
    }
  }
  return [done, total];
}

/** Checklist status for one slot and an optional explanation. */
export function slotStatus(engine: EngineDef, installed: Installed, slotKey: string): [SlotStatus, string | undefined] {
  const slot = SLOT_BY_KEY[slotKey];
  const state = requirementState(engine, installed, slotKey);
  if (has(installed, slotKey)) {
    const part = PART_BY_ID[installed[slotKey]];
    if (!part) return ["Incompatible", "Unknown component."];
    const fits = fitsEngine(part, engine);
    if (!fits[0]) return ["Incompatible", fits[1]];
    const ok = interactionCheck(engine, without(installed, slotKey), part);
    if (!ok[0]) return ["Incompatible", ok[1]];
    return ["Installed", undefined];
  }
  if (state === "NotApplicable") {
    if (slotKey === "BlowOff" && engine.fuel === "Diesel") return ["NotRequired", "Diesels do not use a blow-off valve."];
    return ["NotRequired", "Not required for a naturally aspirated build."];
  }
  for (const prereq of prerequisitesFor(slot, engine)) {
    if (!has(installed, prereq) && requirementState(engine, installed, prereq) !== "NotApplicable")
      return ["Blocked", "Needs: " + slotDisplayName(SLOT_BY_KEY[prereq], engine)];
  }
  if (state === "Optional") return ["Ready", "Optional"];
  return ["Ready", undefined];
}

/** All parts that could go in a slot on this engine (fit-wise), in catalog order. */
export function optionsFor(engine: EngineDef, slotKey: string): PartDef[] {
  return (PARTS_BY_SLOT[slotKey] ?? []).filter((part) => fitsEngine(part, engine)[0]);
}

/**
 * Soft warnings: legal builds that will behave badly. Shown in the checklist
 * and reflected by the simulation (they are not cosmetic).
 */
export function warnings(engine: EngineDef, installed: Installed): string[] {
  const out: string[] = [];
  const cam = partOf(installed, "Camshaft");
  const valves = partOf(installed, "Valvetrain");
  if (cam && valves && engine.architecture !== "Rotary" && (cam.mods.springReq ?? 1) > (valves.mods.springRate ?? 1))
    out.push("Valve springs are too soft for these camshafts: valves will float at lower RPM.");
  const turbo = partOf(installed, "Turbo");
  if (turbo && turbo.mods.config !== "NA") {
    const ic = partOf(installed, "Intercooler");
    if (ic && ic.mods.effectiveness <= 0) out.push("No intercooler: hot charge air will raise knock risk and cut power.");
    if (engine.fuel !== "Diesel" && !has(installed, "BlowOff"))
      out.push("No blow-off valve fitted: expect compressor surge on lift-off.");
    const bov = partOf(installed, "BlowOff");
    if (bov && bov.mods.kind === "None") out.push("Compressor surge on every lift-off will slowly wear the turbo.");
    if (engine.architecture === "Rotary") {
      const seals = partOf(installed, "Valvetrain");
      if (seals && seals.id === "apex_stock") out.push("Stock apex seals are fragile under boost. Keep timing conservative.");
    }
    const ecu = partOf(installed, "ECU");
    const wg = partOf(installed, "Wastegate");
    if (ecu && ecu.mods.tier === 0 && wg && wg.mods.solenoid)
      out.push("The factory ECU cannot drive the boost solenoid: boost stays at wastegate spring pressure.");
  }
  if (!has(installed, "AirIntake") && has(installed, "IntakeManifold"))
    out.push("No air filter: unfiltered air accelerates engine wear.");
  if (has(installed, "ExhaustPiping") && !has(installed, "Muffler")) out.push("No muffler: the exhaust will be extremely loud.");
  else if (!has(installed, "ExhaustPiping") && has(installed, "Turbo"))
    out.push("Open headers: no exhaust piping or muffler fitted.");
  const ecu = partOf(installed, "ECU");
  const fuel = partOf(installed, "FuelSystem");
  if (ecu && ecu.mods.tier === 0 && fuel && fuel.id !== "fuel_stock" && fuel.id !== "dfuel_stock")
    out.push("Factory ECU: bigger injectors are used, but fuel and timing maps cannot be optimised.");
  return out;
}
