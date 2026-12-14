// What the interface reads from the game, in one place: the profile, the
// install queue, the condition of the engine on the stand and the dyno run
// in progress. It also turns the game's events into "dirty" keys so that
// open panels rebuild only when something they show has changed.

import { ENGINE_BY_ID, type EngineDef } from "../data/engines";
import { PART_BY_ID, priceFor } from "../data/parts";
import * as Progression from "../data/progression";
import type { DynoMessage, Game, Jobs } from "../game/game";
import * as Profile from "../game/profile";
import type { Build, Settings } from "../game/profile";
import type { Phase, Sample } from "../sim/dyno";
import type { Snapshot } from "../sim/engineSimulation";
import type { UnitSystem } from "./fmt";

export const MAX_DYNO_SAMPLES = 600;
/** Seconds between polls of the engine's condition (warnings, health). */
export const DETAILS_POLL = 0.25;

export interface DynoView {
  visitor: boolean;
  active: boolean;
  startRpm: number;
  endRpm: number;
  redline: number;
  phase: Phase;
  target: number;
  samples: Sample[];
  result?: Extract<DynoMessage, { kind: "result" }>;
}

export type Details = NonNullable<ReturnType<Game["details"]>>;

type DirtyListener = (keys: ReadonlySet<string>) => void;

/** Signature of the engine details that the panels show (rounded so a running engine does not refresh constantly). */
export function detailsSignature(d: Details | undefined): string {
  if (!d) return "";
  const health = Object.keys(d.health)
    .sort()
    .map((k) => `${k}:${Math.round(d.health[k])}`)
    .join(",");
  return `${d.failed ? 1 : 0}|${d.failure ?? ""}|${d.dyno ? 1 : 0}|${d.warnings.join(",")}|${health}|${Math.round(d.wear * 10)}|${Object.keys(d.causes).sort().join(",")}`;
}

export class UiState {
  readonly game: Game;
  jobs: Jobs;
  details?: Details;
  /** The dyno run in progress (own or visitor). */
  dyno?: DynoView;
  /** The last finished run, with its live samples. */
  lastDyno?: DynoView;
  private detailsClock = 0;
  private detailsKey = "";
  private readonly listeners = new Set<DirtyListener>();
  private readonly unsubscribe: (() => void)[] = [];

  constructor(game: Game) {
    this.game = game;
    this.jobs = game.jobs();
    this.details = game.details();
    this.detailsKey = detailsSignature(this.details);
    this.unsubscribe.push(
      game.on("change", (dirty) => {
        const keys = new Set<string>();
        for (const [key, value] of Object.entries(dirty)) {
          if (key === "builds") {
            if (value && Object.keys(value).length > 0) keys.add("builds");
          } else if (value) keys.add(key);
        }
        if (keys.size > 0) this.emit(keys);
      }),
      game.on("jobs", (jobs) => {
        this.jobs = jobs;
        this.emit(new Set(["jobs"]));
      }),
      game.on("focus", () => {
        this.pollDetails(true);
        this.emit(new Set(["focus", "engine", "dyno"]));
      }),
      game.on("dyno", (message) => this.applyDyno(message)),
    );
  }

  onDirty(fn: DirtyListener): () => void {
    this.listeners.add(fn);
    return () => this.listeners.delete(fn);
  }

  private emit(keys: ReadonlySet<string>): void {
    for (const fn of [...this.listeners]) fn(keys);
  }

  private applyDyno(message: DynoMessage): void {
    if (message.kind === "start") {
      this.dyno = {
        visitor: message.visitor,
        active: true,
        startRpm: message.startRpm,
        endRpm: message.endRpm,
        redline: message.redline,
        phase: "Starting",
        target: 0,
        samples: [],
      };
      this.emit(new Set(["dyno"]));
    } else if (message.kind === "progress") {
      const run = this.dyno;
      if (!run) return;
      run.phase = message.phase;
      run.target = message.target;
      for (const sample of message.samples) {
        if (run.samples.length >= MAX_DYNO_SAMPLES) break;
        run.samples.push(sample);
      }
      // Live samples are drawn by the dyno panel's step, not by a rebuild.
    } else {
      const run = this.dyno;
      if (run) {
        run.active = false;
        run.result = message;
        this.lastDyno = run;
      }
      this.dyno = undefined;
      this.pollDetails(true);
      this.emit(new Set(["dyno", "engine"]));
    }
  }

  /** Called every frame: polls the engine's condition. */
  step(dt: number): void {
    this.detailsClock -= dt;
    if (this.detailsClock <= 0) {
      this.detailsClock = DETAILS_POLL;
      this.pollDetails(false);
    }
  }

  private pollDetails(force: boolean): void {
    this.details = this.game.details();
    const key = detailsSignature(this.details);
    if (key !== this.detailsKey || force) {
      const changed = key !== this.detailsKey;
      this.detailsKey = key;
      if (changed && !force) this.emit(new Set(["engine"]));
    }
  }

  dispose(): void {
    for (const off of this.unsubscribe) off();
    this.listeners.clear();
  }

  // ----- queries -------------------------------------------------------------------

  /** Unix time in seconds (daily resets, challenges). */
  now(): number {
    return this.game.clock();
  }

  /** Game time in seconds (install jobs). */
  time(): number {
    return this.game.time;
  }

  get profile(): Profile.Profile {
    return this.game.profile;
  }

  /** The balance (Infinity in the sandbox, where money is unlimited). */
  money(): number {
    return this.unlimitedMoney() ? Number.POSITIVE_INFINITY : this.game.profile.money;
  }

  unlimitedMoney(): boolean {
    return this.game.profile.settings.sandbox === true;
  }

  settings(): Settings {
    return this.game.profile.settings;
  }

  units(): UnitSystem {
    return this.game.profile.settings.units === "Imperial" ? "Imperial" : "Metric";
  }

  activeBuild(): Build | undefined {
    return this.game.activeBuild();
  }

  /** The build on the stand the player is looking at (own or visitor). */
  focusedBuild(): Build | undefined {
    return this.game.focusedBuild();
  }

  visiting(): boolean {
    return this.game.focus === "visitor" && this.game.visitor !== undefined;
  }

  buildList(): Build[] {
    const profile = this.game.profile;
    return profile.buildOrder.map((id) => profile.builds[id]).filter((b): b is Build => b !== undefined);
  }

  ownsEngine(engineId: string): boolean {
    return this.game.profile.ownedEngines[engineId] === true;
  }

  ownsPart(partId: string, engineId: string): boolean {
    return Profile.ownsPart(this.game.profile, partId, engineId);
  }

  partPrice(partId: string, engineId: string): number {
    const part = PART_BY_ID[partId];
    const engine = ENGINE_BY_ID[engineId];
    return part && engine ? priceFor(part, engine) : 0;
  }

  needsPurchase(partId: string, engineId: string): boolean {
    return !this.ownsPart(partId, engineId);
  }

  installTime(slot: string, removing = false): number {
    return Progression.installTime(slot, this.settings().fastInstall === true, removing);
  }

  /** Whether install work is queued or running. */
  busy(): boolean {
    return this.jobs.current !== undefined || this.jobs.queued.length > 0;
  }

  /** Live readings of the engine on the stand the player is looking at. */
  telemetry(): Snapshot | undefined {
    return this.game.focused()?.sim.snapshot();
  }

  /** The dyno run of the engine being looked at, if any. */
  focusedDyno(): DynoView | undefined {
    const run = this.dyno;
    return run && run.visitor === this.visiting() ? run : undefined;
  }

  engineOf(build: Build | undefined): EngineDef | undefined {
    return build ? ENGINE_BY_ID[build.engineId] : undefined;
  }
}
