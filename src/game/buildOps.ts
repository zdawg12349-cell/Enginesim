// Build operations on a profile: create, rename, duplicate, delete, install
// planning and application, tuning, paint, repairs and dyno result
// bookkeeping. Pure logic over a request context (see economy.ts). The timing
// of installs (the animated jobs) is handled by the game; this module decides
// what is legal and what it costs.

import { ENGINE_BY_ID, getEngine } from "../data/engines";
import { getPart } from "../data/parts";
import { SLOTS, SLOT_BY_KEY, isSlotKey, slotDisplayName } from "../data/slots";
import * as Progression from "../data/progression";
import * as Compat from "../sim/compatibility";
import * as Ecu from "../sim/ecu";
import * as Damage from "../sim/damage";
import type { DynoResult } from "../sim/dyno";
import { money } from "../util/format";
import { displayName, integer } from "../util/validate";
import * as Economy from "./economy";
import type { Ctx, Outcome } from "./economy";
import { newBuild, ownsPart, type Build, type CurvePoint, type ResultSummary } from "./profile";

const has = (o: object, k: string): boolean => Object.prototype.hasOwnProperty.call(o, k);

export function markBuild(ctx: Ctx, build: Build): void {
  build.updated = ctx.now;
  ctx.dirty.builds = ctx.dirty.builds ?? {};
  ctx.dirty.builds[build.id] = true;
}

export function get(ctx: Ctx, buildId: unknown): Build | undefined {
  if (typeof buildId !== "string" || !has(ctx.profile.builds, buildId)) return undefined;
  return ctx.profile.builds[buildId];
}

export function active(ctx: Ctx): Build | undefined {
  return get(ctx, ctx.profile.activeBuild);
}

export function ecuTier(build: Build): number {
  const ecu = getPart(build.installed.ECU);
  return ecu ? (ecu.mods.tier ?? 0) : 0;
}

export function activeTune(build: Build): Ecu.Tune {
  return build.tunes[build.activeTune];
}

// ---------------------------------------------------------------------------
// Build management
// ---------------------------------------------------------------------------

export function uniqueName(ctx: Ctx, base: string): string {
  const taken = new Set(Object.values(ctx.profile.builds).map((b) => b.name));
  if (!taken.has(base)) return base;
  for (let i = 2; i <= 99; i++) {
    const candidate = `${base} #${i}`;
    if (candidate.length <= 32 && !taken.has(candidate)) return candidate;
  }
  return base;
}

/** Creates a new build (bare block on the stand). */
export function create(ctx: Ctx, engineId: unknown, name?: unknown): Outcome<Build> {
  const profile = ctx.profile;
  const engine = getEngine(engineId);
  if (!engine) return [false, "Unknown engine."];
  if (!profile.ownedEngines[engine.id]) return [false, "Buy this engine first."];
  if (profile.buildOrder.length >= Progression.MAX_BUILDS) {
    return [false, `You can keep up to ${Progression.MAX_BUILDS} builds. Delete one first.`];
  }
  let finalName: string;
  if (name !== undefined && name !== null && name !== "") {
    const [ok, cleaned] = displayName(name);
    if (!ok) return [false, "Build names must be 1-32 characters."];
    finalName = cleaned;
  } else {
    finalName = uniqueName(ctx, engine.name);
  }
  const id = "b" + profile.nextBuildId;
  profile.nextBuildId += 1;
  const build = newBuild(id, engine.id, finalName, ctx.now);
  profile.builds[id] = build;
  profile.buildOrder.push(id);
  profile.activeBuild = id;
  ctx.dirty.buildOrder = true;
  ctx.dirty.activeBuild = true;
  markBuild(ctx, build);
  return [true, build];
}

export function rename(ctx: Ctx, buildId: unknown, name: unknown): Outcome {
  const build = get(ctx, buildId);
  if (!build) return [false, "Unknown build."];
  const [ok, cleaned] = displayName(name);
  if (!ok) return [false, "Build names must be 1-32 characters without special characters."];
  build.name = cleaned;
  markBuild(ctx, build);
  return [true, undefined];
}

/** Copies a build (parts, tunes, paint, condition). Results are not copied. */
export function duplicate(ctx: Ctx, buildId: unknown): Outcome<Build> {
  const source = get(ctx, buildId);
  if (!source) return [false, "Unknown build."];
  const created = create(ctx, source.engineId);
  if (!created[0]) return created;
  const copy = created[1];
  copy.name = uniqueName(ctx, source.name);
  copy.installed = { ...source.installed };
  copy.tunes = source.tunes.map(Ecu.copy);
  copy.tuneNames = source.tuneNames.slice();
  copy.activeTune = source.activeTune;
  copy.health = { ...source.health };
  copy.wear = source.wear;
  copy.paint = Object.fromEntries(Object.entries(source.paint).map(([k, v]) => [k, { ...v }]));
  copy.completedOnce = source.completedOnce;
  markBuild(ctx, copy);
  return [true, copy];
}

export function remove(ctx: Ctx, buildId: unknown): Outcome {
  const profile = ctx.profile;
  const build = get(ctx, buildId);
  if (!build) return [false, "Unknown build."];
  delete profile.builds[build.id];
  profile.buildOrder = profile.buildOrder.filter((id) => id !== build.id);
  if (profile.activeBuild === build.id) {
    profile.activeBuild = profile.buildOrder[0];
    ctx.dirty.activeBuild = true;
  }
  ctx.dirty.buildOrder = true;
  ctx.dirty.builds = ctx.dirty.builds ?? {};
  ctx.dirty.builds[build.id] = true;
  return [true, undefined];
}

export function select(ctx: Ctx, buildId: unknown): Outcome {
  const build = get(ctx, buildId);
  if (!build) return [false, "Unknown build."];
  ctx.profile.activeBuild = build.id;
  ctx.dirty.activeBuild = true;
  return [true, undefined];
}

export function paint(ctx: Ctx, buildId: unknown, zone: unknown, color: unknown, finish: unknown): Outcome {
  const build = get(ctx, buildId);
  if (!build) return [false, "Unknown build."];
  if (typeof zone !== "string" || !Progression.PAINT_ZONES.includes(zone)) return [false, "Unknown paint zone."];
  if (typeof color !== "string" || !has(Progression.PAINT_BY_ID, color)) return [false, "Unknown colour."];
  if (typeof finish !== "string" || !Progression.PAINT_FINISHES.includes(finish)) return [false, "Unknown finish."];
  const current = build.paint[zone];
  if (current && current.color === color && current.finish === finish) return [true, undefined];
  const charged = Economy.charge(ctx, Progression.PAINT_PRICE);
  if (!charged[0]) return charged;
  build.paint[zone] = { color, finish };
  markBuild(ctx, build);
  return [true, undefined];
}

// ---------------------------------------------------------------------------
// Installation planning
// ---------------------------------------------------------------------------

export interface Plan {
  action: "Install" | "Remove";
  buildId: string;
  slot: string;
  partId?: string;
  replacing?: string;
  duration: number;
}

/**
 * Validates an install against `installed` (the projected state including
 * queued jobs) and, with autoBuy, buys the part.
 */
export function planInstall(
  ctx: Ctx,
  build: Build,
  installed: Compat.Installed,
  slotKey: unknown,
  partId: unknown,
  autoBuy: boolean,
): Outcome<Plan> {
  const engine = ENGINE_BY_ID[build.engineId];
  if (!isSlotKey(slotKey)) return [false, "Unknown slot."];
  const part = getPart(partId);
  if (!part || part.slot !== slotKey) return [false, "That part does not belong in this slot."];
  if (installed[slotKey] === part.id) return [false, "That part is already installed."];
  const fits = Compat.fitsEngine(part, engine);
  if (!fits[0]) return fits;
  const replacing = installed[slotKey];
  if (replacing) {
    const deps = Compat.dependents(engine, installed, slotKey);
    if (deps.length > 0) {
      const names = deps.map((key) => slotDisplayName(SLOT_BY_KEY[key], engine));
      return [false, "To swap this part, first remove: " + names.join(", ")];
    }
  }
  const check = Compat.checkInstall(engine, installed, slotKey, part.id);
  if (!check[0]) return check;
  if (!ownsPart(ctx.profile, part.id, engine.id)) {
    if (!autoBuy) return [false, "You do not own this part yet."];
    const bought = Economy.buyPart(ctx, part.id, engine.id);
    if (!bought[0]) return bought;
  }
  const fast = ctx.profile.settings.fastInstall;
  let duration = Progression.installTime(slotKey, fast);
  if (replacing) duration += Progression.installTime(slotKey, fast, true);
  return [true, { action: "Install", buildId: build.id, slot: slotKey, partId: part.id, replacing, duration }];
}

export function planRemove(ctx: Ctx, build: Build, installed: Compat.Installed, slotKey: unknown): Outcome<Plan> {
  const engine = ENGINE_BY_ID[build.engineId];
  if (!isSlotKey(slotKey)) return [false, "Unknown slot."];
  const check = Compat.checkRemove(engine, installed, slotKey);
  if (!check[0]) return check;
  return [
    true,
    {
      action: "Remove",
      buildId: build.id,
      slot: slotKey,
      partId: installed[slotKey],
      replacing: undefined,
      duration: Progression.installTime(slotKey, ctx.profile.settings.fastInstall, true),
    },
  ];
}

/** Applies the projected effect of a plan to an installed map. */
export function project(installed: Compat.Installed, plan: Plan): void {
  if (plan.action === "Install" && plan.partId) installed[plan.slot] = plan.partId;
  else delete installed[plan.slot];
}

/** Completes a job: re-validates against the real build, then applies it. */
export function applyPlan(ctx: Ctx, plan: Plan): Outcome {
  const build = get(ctx, plan.buildId);
  if (!build) return [false, "The build no longer exists."];
  const engine = ENGINE_BY_ID[build.engineId];
  if (plan.action === "Install") {
    const partId = plan.partId ?? "";
    const without = { ...build.installed };
    delete without[plan.slot];
    if (plan.replacing && Compat.dependents(engine, build.installed, plan.slot).length > 0) {
      return [false, "Other parts now depend on this slot."];
    }
    const check = Compat.checkInstall(engine, without, plan.slot, partId);
    if (!check[0]) return check;
    if (!ownsPart(ctx.profile, partId, engine.id)) return [false, "You no longer own this part."];
    build.installed[plan.slot] = partId;
    // A fresh part replaces a worn or damaged one.
    if ((Damage.COMPONENTS as readonly string[]).includes(plan.slot)) build.health[plan.slot] = 100;
    Economy.stat(ctx, "partsInstalled", 1);
    Economy.progress(ctx, "install", 1);
  } else {
    const check = Compat.checkRemove(engine, build.installed, plan.slot);
    if (!check[0]) return check;
    delete build.installed[plan.slot];
  }
  markBuild(ctx, build);
  checkCompletion(ctx, build);
  return [true, undefined];
}

/** The first time a build becomes runnable counts as a completed build. */
export function checkCompletion(ctx: Ctx, build: Build): void {
  if (build.completedOnce) return;
  const engine = ENGINE_BY_ID[build.engineId];
  if (Compat.canStart(engine, build.installed)[0]) {
    build.completedOnce = true;
    markBuild(ctx, build);
    Economy.note(ctx, "Build", build.name + " is fully assembled and ready to start!");
    Economy.stat(ctx, "buildsCompleted", 1);
  }
}

/**
 * Install plan for every empty slot using the engine's factory parts, in a
 * valid assembly order. Parts the player does not own are skipped, and so is
 * anything that depends on them.
 */
export function stockOrder(ctx: Ctx, build: Build, installed: Compat.Installed): { slot: string; partId: string }[] {
  const engine = ENGINE_BY_ID[build.engineId];
  const out: { slot: string; partId: string }[] = [];
  const projected = { ...installed };
  let progressed = true;
  while (progressed) {
    progressed = false;
    for (const slot of SLOTS) {
      const partId = engine.stock[slot.key];
      if (
        partId &&
        !projected[slot.key] &&
        ownsPart(ctx.profile, partId, engine.id) &&
        Compat.checkInstall(engine, projected, slot.key, partId)[0]
      ) {
        out.push({ slot: slot.key, partId });
        projected[slot.key] = partId;
        progressed = true;
      }
    }
  }
  return out;
}

/** Removal order back to the bare block: each part only once nothing depends on it. */
export function teardownOrder(build: Build, installed: Compat.Installed): string[] {
  const engine = ENGINE_BY_ID[build.engineId];
  const out: string[] = [];
  const projected = { ...installed };
  let progressed = true;
  while (progressed) {
    progressed = false;
    for (let i = SLOTS.length - 1; i >= 0; i--) {
      const key = SLOTS[i].key;
      if (key !== "Block" && projected[key] && Compat.dependents(engine, projected, key).length === 0) {
        out.push(key);
        delete projected[key];
        progressed = true;
      }
    }
  }
  return out;
}

// ---------------------------------------------------------------------------
// Tuning
// ---------------------------------------------------------------------------

export function patchTune(ctx: Ctx, build: Build, patch: unknown): Outcome {
  const result = Ecu.applyPatch(build.engineId, ecuTier(build), activeTune(build), patch);
  if (!result[0]) return result;
  build.tunes[build.activeTune] = result[1];
  markBuild(ctx, build);
  Economy.stat(ctx, "tuneEdits", 1);
  Economy.progress(ctx, "tune", 1);
  return [true, undefined];
}

export function selectTune(ctx: Ctx, build: Build, slot: unknown): Outcome {
  const [ok, index] = integer(slot, 0, Progression.TUNE_SLOTS - 1);
  if (!ok) return [false, "Unknown tune slot."];
  build.activeTune = index;
  markBuild(ctx, build);
  return [true, undefined];
}

export function renameTune(ctx: Ctx, build: Build, slot: unknown, name: unknown): Outcome {
  const okSlot = integer(slot, 0, Progression.TUNE_SLOTS - 1);
  const okName = displayName(name);
  if (!okSlot[0] || !okName[0]) return [false, "Tune names must be 1-32 characters."];
  build.tuneNames[okSlot[1]] = okName[1];
  markBuild(ctx, build);
  return [true, undefined];
}

export function copyTune(ctx: Ctx, build: Build, from: unknown, to: unknown): Outcome {
  const a = integer(from, 0, Progression.TUNE_SLOTS - 1);
  const b = integer(to, 0, Progression.TUNE_SLOTS - 1);
  if (!a[0] || !b[0] || a[1] === b[1]) return [false, "Choose two different tune slots."];
  build.tunes[b[1]] = Ecu.copy(build.tunes[a[1]]);
  markBuild(ctx, build);
  return [true, undefined];
}

/** Resets the active tune slot to the factory calibration. */
export function resetTune(ctx: Ctx, build: Build): Outcome {
  build.tunes[build.activeTune] = Ecu.defaultTune(build.engineId);
  markBuild(ctx, build);
  return [true, undefined];
}

// ---------------------------------------------------------------------------
// Condition
// ---------------------------------------------------------------------------

export function repairQuote(build: Build): [number, Record<string, number>] {
  return Progression.repairCost(ENGINE_BY_ID[build.engineId], build.installed, build.health);
}

export function repair(ctx: Ctx, build: Build): Outcome {
  const [cost] = repairQuote(build);
  if (cost <= 0) return [false, "Nothing needs repairing."];
  const charged = Economy.charge(ctx, cost);
  if (!charged[0]) return charged;
  build.health = Damage.newHealth();
  markBuild(ctx, build);
  Economy.note(ctx, "Repair", `Repaired ${build.name} for ${money(cost)}.`);
  Economy.stat(ctx, "repairs", 1);
  return [true, undefined];
}

export function rebuildCost(build: Build): number {
  return Progression.rebuildCost(ENGINE_BY_ID[build.engineId], build.installed, build.wear);
}

export function rebuild(ctx: Ctx, build: Build): Outcome {
  const cost = rebuildCost(build);
  if (cost <= 0) return [false, "The engine is not worn enough to need a rebuild."];
  const charged = Economy.charge(ctx, cost);
  if (!charged[0]) return charged;
  build.wear = 0;
  markBuild(ctx, build);
  Economy.note(ctx, "Repair", `Rebuilt ${build.name} for ${money(cost)}.`);
  return [true, undefined];
}

// ---------------------------------------------------------------------------
// Dyno results
// ---------------------------------------------------------------------------

export const CURVE_POINTS = 40;

const r1 = (x: number): number => Math.floor(x * 10 + 0.5) / 10;

/** Compact summary of a dyno result for storage and comparison graphs. */
export function summarize(result: DynoResult, tuneSlot: number, now: number, label: string): ResultSummary {
  const samples = result.samples;
  const curve: CurvePoint[] = [];
  const n = samples.length;
  const point = (i: number): CurvePoint => {
    const s = samples[i];
    return [Math.floor(s.rpm + 0.5), r1(s.hp), r1(s.torque), r1(s.boost)];
  };
  if (n > 0) {
    const step = Math.max(1, n / CURVE_POINTS);
    // Luau walked 1-based indices i = 1, 1+step, ... with floor(i).
    for (let i = 1; i <= n; i += step) curve.push(point(Math.floor(i) - 1));
    const last = point(n - 1);
    if (curve[curve.length - 1][0] !== last[0]) curve.push(last);
  }
  return {
    peakHp: result.peakHp,
    peakHpRpm: result.peakHpRpm,
    peakTorque: result.peakTorque,
    peakTorqueRpm: result.peakTorqueRpm,
    maxBoost: result.maxBoost,
    maxEgt: result.maxEgt,
    minLambda: result.minLambda,
    knockSeconds: result.knockSeconds,
    time: now,
    tuneSlot,
    reward: 0,
    naturallyAspirated: result.naturallyAspirated,
    stockBlock: result.stockBlock,
    diesel: result.diesel,
    label,
    curve,
  };
}

export function recordResult(ctx: Ctx, build: Build, summary: ResultSummary): void {
  build.results.unshift(summary);
  build.results.length = Math.min(build.results.length, Progression.MAX_RESULTS_PER_BUILD);
  if (!build.bestResult || summary.peakHp > build.bestResult.peakHp) build.bestResult = summary;
  build.lastRunTune = Ecu.copy(activeTune(build));
  markBuild(ctx, build);
}
