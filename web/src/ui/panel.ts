// What every interface panel gets (Ctx) and provides (Panel), plus shared
// helpers for build, engine and part lookups.

import { ENGINE_BY_ID, type EngineDef } from "../data/engines";
import { PART_BY_ID } from "../data/parts";
import type { Game, Jobs, Response } from "../game/game";
import type { Build } from "../game/profile";
import * as BuildModel from "../sim/buildModel";
import type { Stage } from "../view/stage";
import type { UiSoundName } from "./dom";
import { h } from "./dom";
import type { UnitSystem } from "./fmt";
import type { UiState } from "./state";

/** The parts of the page the panels can drive besides the game. */
export interface App {
  /** The 3D view (undefined when WebGL is unavailable). */
  stage?: Stage;
  /** On-screen pedal / engine control mode. */
  control: { on: boolean; set(on: boolean): void };
  /** Audio status line for Settings. */
  audioStatus(): string;
  /** Starts audio (from a click). */
  unlockAudio(): void;
}

export interface Ctx {
  game: Game;
  state: UiState;
  app: App;
  /** Sends a request; failures are shown as a toast. */
  request(action: string, payload?: Record<string, unknown>): Response;
  open(id: string, args?: unknown): void;
  close(): void;
  sound(name: UiSoundName): void;
  units(): UnitSystem;
  touch: boolean;
}

export interface Panel {
  id: string;
  title: string;
  el: HTMLElement;
  refresh(): void;
  step?(dt: number): void;
  opened?(args?: unknown): void;
  closed?(): void;
  /** State changes that need a refresh: profile sections plus "jobs", "engine", "dyno", "focus". */
  watches: ReadonlySet<string>;
}

export function set(...keys: string[]): ReadonlySet<string> {
  return new Set(keys);
}

/** A panel root holding one scrolling list (most panels). */
export function scrolling(id: string): { root: HTMLDivElement; body: HTMLDivElement } {
  const body = h("div", { class: "panel-body", name: "Body" });
  const root = h("div", { class: `panel panel-${id}`, name: id }, body);
  return { root, body };
}

let specCache: { key: string; spec: BuildModel.Spec } | undefined;

/** Derived spec of a build (cached for the last build asked about). */
export function specOf(build: Build): BuildModel.Spec | undefined {
  const key = build.engineId + "|" + Object.keys(build.installed).sort().map((k) => `${k}=${build.installed[k]}`).join(",");
  if (specCache && specCache.key === key) return specCache.spec;
  try {
    const spec = BuildModel.derive(build.engineId, build.installed);
    specCache = { key, spec };
    return spec;
  } catch {
    return undefined;
  }
}

export interface BuildInfo {
  build: Build;
  engine: EngineDef;
  spec?: BuildModel.Spec;
}

/** The player's own active build with its engine and derived spec. */
export function activeBuild(state: UiState): BuildInfo | undefined {
  return info(state.activeBuild());
}

/** The build being looked at (own, or a visiting build). */
export function focusedBuild(state: UiState): BuildInfo | undefined {
  return info(state.focusedBuild());
}

function info(build: Build | undefined): BuildInfo | undefined {
  if (!build) return undefined;
  const engine = ENGINE_BY_ID[build.engineId];
  if (!engine) return undefined;
  return { build, engine, spec: specOf(build) };
}

/** Installed parts once the current and queued jobs finish (what new installs are checked against). */
export function projected(build: Build, jobs: Jobs): Record<string, string> {
  const installed = { ...build.installed };
  if (jobs.current && jobs.current.buildId !== build.id) return installed;
  const list = [...(jobs.current ? [jobs.current] : []), ...jobs.queued];
  for (const job of list) {
    if (job.action === "Install" && job.partId) installed[job.slot] = job.partId;
    else if (job.action === "Remove") delete installed[job.slot];
  }
  return installed;
}

export function partName(partId: string | undefined): string {
  const part = partId ? PART_BY_ID[partId] : undefined;
  return part ? part.name : "—";
}

/** ECU tier of a build (mirrors BuildOps.ecuTier). */
export function ecuTier(build: Build): number {
  const id = build.installed.ECU;
  const ecu = id ? PART_BY_ID[id] : undefined;
  return ecu && typeof ecu.mods.tier === "number" ? ecu.mods.tier : 0;
}
