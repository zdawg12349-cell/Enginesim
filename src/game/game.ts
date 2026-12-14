// The single-player game: holds the profile and runs everything that the
// Roblox server used to run (purchases, timed installs, the engine, the dyno,
// rewards, leaderboards and saving) inside the page.
//
// Every player action goes through `request(action, payload)`, which checks
// the payload shape and lets the same validating game rules decide; the UI
// never edits the profile directly. Prices come from the catalogue and every
// performance number comes from this game's own simulation.

import { ENGINE_BY_ID } from "../data/engines";
import * as Progression from "../data/progression";
import * as BuildModel from "../sim/buildModel";
import * as Dyno from "../sim/dyno";
import { EngineSimulation, type SimEvent } from "../sim/engineSimulation";
import * as Ecu from "../sim/ecu";
import * as Damage from "../sim/damage";
import { isPlainObject, number as validNumber } from "../util/validate";
import * as Economy from "./economy";
import type { Ctx, Dirty, Note, Outcome } from "./economy";
import * as BuildOps from "./buildOps";
import type { Plan } from "./buildOps";
import * as Profile from "./profile";
import type { Board, BoardEntry, Build, ResultSummary } from "./profile";
import * as Share from "./share";

// ---------------------------------------------------------------------------
// Storage
// ---------------------------------------------------------------------------

/** The subset of the Web Storage API the game needs. */
export interface KeyValueStore {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
  removeItem(key: string): void;
}

export class MemoryStore implements KeyValueStore {
  private data = new Map<string, string>();
  getItem(key: string): string | null {
    return this.data.has(key) ? (this.data.get(key) as string) : null;
  }
  setItem(key: string, value: string): void {
    this.data.set(key, value);
  }
  removeItem(key: string): void {
    this.data.delete(key);
  }
}

export const SAVE_PREFIX = "engineWorkshop";

/** Validated save namespace ("main" unless the page was opened with ?profile=name). */
export function namespaceFrom(value: unknown): string {
  return typeof value === "string" && /^[a-z0-9-]{1,24}$/.test(value) ? value : "main";
}

// ---------------------------------------------------------------------------
// Events
// ---------------------------------------------------------------------------

export interface PlanView {
  action: "Install" | "Remove";
  slot: string;
  partId?: string;
  replacing?: string;
  duration: number;
}

export interface JobView extends PlanView {
  buildId: string;
  startedAt: number;
  endsAt: number;
}

export interface Jobs {
  current?: JobView;
  queued: PlanView[];
}

export type DynoMessage =
  | { kind: "start"; startRpm: number; endRpm: number; redline: number; visitor: boolean }
  | { kind: "progress"; phase: Dyno.Phase; target: number; samples: Dyno.Sample[]; visitor: boolean }
  | {
      kind: "result";
      valid: boolean;
      reason?: string;
      summary?: ResultSummary;
      reward: number;
      damageTaken: number;
      failure?: string;
      visitor: boolean;
      newRecords: Board[];
    };

export interface GameEvents {
  change: Dirty;
  note: Note;
  jobs: Jobs;
  dyno: DynoMessage;
  sim: { visitor: boolean; events: SimEvent[] };
  focus: "own" | "visitor";
  saved: { ok: boolean; reason?: string };
}

type Listener<T> = (value: T) => void;

// ---------------------------------------------------------------------------
// Engine sessions
// ---------------------------------------------------------------------------

export interface EngineSession {
  visitor: boolean;
  buildId: string;
  sim: EngineSimulation;
  throttle: number;
  launch: boolean;
  dyno?: Dyno.DynoRun;
  dynoTuneSlot: number;
  lastPhase?: Dyno.Phase;
  lastPersist: number;
}

export function isEngineActive(sim: EngineSimulation): boolean {
  const s = sim.s;
  return s.running || s.cranking || s.rpm > 1;
}

export interface Response {
  ok: boolean;
  reason?: string;
  data?: unknown;
}

export interface GameOptions {
  store?: KeyValueStore;
  namespace?: string;
  /** Unix time in seconds. */
  clock?: () => number;
}

export const PERSIST_SECONDS = 20;
export const AUTOSAVE_SECONDS = 30;
export const PLAYTIME_STEP = 5;
export const MAX_QUEUE = 30;

export class Game {
  readonly store: KeyValueStore;
  readonly namespace: string;
  readonly clock: () => number;
  profile: Profile.Profile;
  /** Seconds of game time (advanced by tick); jobs and cooldowns use it. */
  time = 0;
  session?: EngineSession;
  visitor?: { build: Build; session: EngineSession };
  focus: "own" | "visitor" = "own";
  private queue: Plan[] = [];
  private current?: { plan: Plan; startedAt: number; endsAt: number };
  private dynoCooldownUntil = 0;
  private playtimeAccum = 0;
  private sinceSave = 0;
  private savePending = false;
  private listeners: { [K in keyof GameEvents]?: Set<Listener<GameEvents[K]>> } = {};
  readonly loadNotes: Note[] = [];

  constructor(opts: GameOptions = {}) {
    this.store = opts.store ?? new MemoryStore();
    this.namespace = namespaceFrom(opts.namespace);
    this.clock = opts.clock ?? (() => Math.floor(Date.now() / 1000));
    this.profile = this.loadProfile();
    // Session start: offline earnings, daily challenges, a starter build.
    const ctx = Economy.newCtx(this.profile, this.clock());
    Economy.payOffline(ctx);
    Economy.refreshChallenges(ctx);
    if (this.profile.buildOrder.length === 0) BuildOps.create(ctx, Progression.STARTER_ENGINE);
    Economy.checkAchievements(ctx);
    this.loadNotes.push(...ctx.notes);
    this.refresh();
    this.save();
  }

  // ----- events --------------------------------------------------------------

  on<K extends keyof GameEvents>(kind: K, fn: Listener<GameEvents[K]>): () => void {
    let set = this.listeners[kind] as Set<Listener<GameEvents[K]>> | undefined;
    if (!set) {
      set = new Set();
      (this.listeners as Record<string, unknown>)[kind] = set;
    }
    set.add(fn);
    return () => set.delete(fn);
  }

  private emit<K extends keyof GameEvents>(kind: K, value: GameEvents[K]): void {
    const set = this.listeners[kind] as Set<Listener<GameEvents[K]>> | undefined;
    if (!set) return;
    for (const fn of [...set]) fn(value);
  }

  notify(kind: Note["kind"], text: string): void {
    this.emit("note", { kind, text });
  }

  // ----- persistence -----------------------------------------------------------

  get saveKey(): string {
    return `${SAVE_PREFIX}:${this.namespace}:save`;
  }

  get backupKey(): string {
    return `${SAVE_PREFIX}:${this.namespace}:backup`;
  }

  private loadProfile(): Profile.Profile {
    const now = this.clock();
    const parse = (text: string | null): unknown => {
      if (text === null) return undefined;
      try {
        return JSON.parse(text);
      } catch {
        return null;
      }
    };
    let text: string | null = null;
    try {
      text = this.store.getItem(this.saveKey);
    } catch {
      this.loadNotes.push({ kind: "Warning", text: "This browser blocks saving: progress will not be kept." });
    }
    let raw = parse(text);
    if (raw === null) {
      // Unreadable main save: fall back to the previous good one.
      raw = parse(this.safeGet(this.backupKey));
      this.loadNotes.push({
        kind: "Warning",
        text: raw ? "The save was damaged; loaded the previous backup." : "The save was damaged and was reset.",
      });
    }
    return Profile.sanitize(raw ?? undefined, now);
  }

  private safeGet(key: string): string | null {
    try {
      return this.store.getItem(key);
    } catch {
      return null;
    }
  }

  /** Writes live engine condition into the profile, then saves. */
  save(): boolean {
    this.persistSession();
    this.profile.lastOnline = this.clock();
    const text = JSON.stringify(this.profile);
    try {
      const previous = this.store.getItem(this.saveKey);
      if (previous !== null && previous !== text) this.store.setItem(this.backupKey, previous);
      this.store.setItem(this.saveKey, text);
      this.sinceSave = 0;
      this.savePending = false;
      this.emit("saved", { ok: true });
      return true;
    } catch (err) {
      const reason = err instanceof Error ? err.message : String(err);
      this.emit("saved", { ok: false, reason });
      return false;
    }
  }

  /** The whole save as JSON text (for a backup file). */
  exportSave(): string {
    this.persistSession();
    return JSON.stringify(this.profile, null, 1);
  }

  /** Replaces the profile with a sanitised save file. The old save stays as the backup. */
  importSave(text: string): Outcome {
    if (this.isBusy()) return [false, "Stop the engine and finish any work first."];
    let raw: unknown;
    try {
      raw = JSON.parse(text);
    } catch {
      return [false, "That file is not an Engine Workshop save."];
    }
    if (!isPlainObject(raw) || !isPlainObject(raw.builds) || !("money" in raw)) {
      return [false, "That file is not an Engine Workshop save."];
    }
    try {
      const current = this.store.getItem(this.saveKey);
      if (current !== null) this.store.setItem(this.backupKey, current);
    } catch {
      // Saving is unavailable; the import still applies for this session.
    }
    this.cancelAllJobs();
    this.session = undefined;
    this.leaveVisitor();
    this.profile = Profile.sanitize(raw, this.clock());
    const ctx = Economy.newCtx(this.profile, this.clock());
    Economy.refreshChallenges(ctx);
    if (this.profile.buildOrder.length === 0) BuildOps.create(ctx, Progression.STARTER_ENGINE);
    this.refresh();
    this.save();
    this.emit("change", { all: true });
    return [true, undefined];
  }

  /** Starts over with a fresh profile (the old save stays as the backup). */
  resetProgress(): Outcome {
    if (this.isBusy()) return [false, "Stop the engine and finish any work first."];
    return this.importSave(JSON.stringify({ ...Profile.create(this.clock()), builds: {}, money: Progression.START_MONEY }));
  }

  // ----- context helpers ---------------------------------------------------------

  /** Runs fn against the profile, then publishes changes and messages. */
  run<T>(fn: (ctx: Ctx) => T): T {
    const ctx = Economy.newCtx(this.profile, this.clock());
    const result = fn(ctx);
    this.finish(ctx);
    return result;
  }

  private finish(ctx: Ctx): void {
    for (const n of ctx.notes) this.emit("note", n);
    if (Object.keys(ctx.dirty).length > 0) {
      this.savePending = true;
      const activeChanged =
        ctx.dirty.activeBuild || (ctx.dirty.builds && this.session && ctx.dirty.builds[this.session.buildId]);
      if (ctx.dirty.activeBuild || ctx.dirty.buildOrder) this.dropJobsForOtherBuilds();
      if (activeChanged || !this.session) this.refresh();
      this.emit("change", ctx.dirty);
    }
  }

  activeBuild(): Build | undefined {
    const id = this.profile.activeBuild;
    return id ? this.profile.builds[id] : undefined;
  }

  /** The session on the stand the player is looking at. */
  focused(): EngineSession | undefined {
    return this.focus === "visitor" && this.visitor ? this.visitor.session : this.session;
  }

  focusedBuild(): Build | undefined {
    return this.focus === "visitor" && this.visitor ? this.visitor.build : this.activeBuild();
  }

  // ----- engine sessions ---------------------------------------------------------

  /** Writes the live condition (health, wear) of the own engine into its build. */
  private persistSession(): void {
    const session = this.session;
    if (!session) return;
    session.lastPersist = this.time;
    const build = this.profile.builds[session.buildId];
    if (!build) return;
    const sim = session.sim;
    let changed = Math.abs(build.wear - sim.wear) > 0.01;
    for (const [key, value] of Object.entries(sim.health)) if (build.health[key] !== value) changed = true;
    if (changed) {
      build.health = { ...sim.health };
      build.wear = sim.wear;
      build.updated = this.clock();
      this.savePending = true;
    }
  }

  /** Creates or refreshes the simulation for the active build. */
  refresh(): void {
    const build = this.activeBuild();
    const session = this.session;
    if (!build) {
      if (session) this.persistSession();
      this.session = undefined;
      return;
    }
    const spec = BuildModel.derive(build.engineId, build.installed);
    const tune = BuildOps.activeTune(build);
    if (session && session.buildId === build.id) {
      if (isEngineActive(session.sim)) {
        // Only the tune can change while running (installs need a stopped engine).
        session.sim.setTune(tune);
      } else {
        session.sim.setBuild(spec, tune);
        session.sim.setHealth(build.health, build.wear);
        if (!session.sim.isDamaged()) session.sim.repair();
      }
      return;
    }
    if (session) {
      session.sim.stop();
      this.persistSession();
    }
    const sim = new EngineSimulation(spec, tune, { authoritative: true, health: build.health, wear: build.wear });
    this.session = {
      visitor: false,
      buildId: build.id,
      sim,
      throttle: 0,
      launch: false,
      dyno: undefined,
      dynoTuneSlot: build.activeTune,
      lastPhase: undefined,
      lastPersist: this.time,
    };
  }

  /** Whether parts may be changed right now. */
  workAllowed(): Outcome {
    const session = this.session;
    if (session) {
      if (session.dyno) return [false, "Finish the dyno run first."];
      if (isEngineActive(session.sim)) return [false, "Stop the engine before working on it."];
    }
    return [true, undefined];
  }

  isBusy(): boolean {
    return !this.workAllowed()[0] || this.hasWork() || !!this.visitor?.session.dyno;
  }

  /** Throttle and launch input for the focused engine (0..1). */
  setInput(throttle: number, launch: boolean): void {
    const session = this.focused();
    if (!session || session.dyno) return;
    const [ok, value] = validNumber(throttle, 0, 1);
    session.throttle = ok ? value : 0;
    session.launch = launch === true;
  }

  // ----- jobs ----------------------------------------------------------------------

  hasWork(): boolean {
    return this.current !== undefined || this.queue.length > 0;
  }

  jobs(): Jobs {
    const view = (plan: Plan): PlanView => ({
      action: plan.action,
      slot: plan.slot,
      partId: plan.partId,
      replacing: plan.replacing,
      duration: plan.duration,
    });
    const current = this.current
      ? { ...view(this.current.plan), buildId: this.current.plan.buildId, startedAt: this.current.startedAt, endsAt: this.current.endsAt }
      : undefined;
    return { current, queued: this.queue.map(view) };
  }

  private sendJobs(): void {
    this.emit("jobs", this.jobs());
  }

  private startNext(): void {
    if (this.current || this.queue.length === 0) return;
    const plan = this.queue.shift() as Plan;
    this.current = { plan, startedAt: this.time, endsAt: this.time + plan.duration };
  }

  private projected(build: Build): Record<string, string> {
    const installed = { ...build.installed };
    if (this.current) BuildOps.project(installed, this.current.plan);
    for (const plan of this.queue) BuildOps.project(installed, plan);
    return installed;
  }

  private enqueue(plans: Plan[]): Outcome {
    if (this.queue.length + plans.length > MAX_QUEUE) {
      return [false, "Too many jobs queued. Wait for the current work to finish."];
    }
    this.queue.push(...plans);
    this.startNext();
    this.sendJobs();
    return [true, undefined];
  }

  private cancelAllJobs(): void {
    this.queue = [];
    this.current = undefined;
    this.sendJobs();
  }

  private dropJobsForOtherBuilds(): void {
    const plan = this.current ? this.current.plan : this.queue[0];
    if (plan && plan.buildId !== this.profile.activeBuild) this.cancelAllJobs();
  }

  private completeJob(): void {
    const job = this.current;
    if (!job) return;
    this.current = undefined;
    const result = this.run((ctx) => BuildOps.applyPlan(ctx, job.plan));
    if (!result[0]) {
      this.notify("Error", "Could not finish the job: " + result[1]);
      // Later jobs probably depended on this one.
      this.queue = [];
    }
    this.startNext();
    this.sendJobs();
  }

  // ----- the frame step --------------------------------------------------------------

  /** Advances the game by dt seconds (called every animation frame). */
  tick(dt: number): void {
    if (!(dt > 0) || !Number.isFinite(dt)) return;
    this.time += dt;
    // Jobs run on wall time, so work continues while the tab is in the background.
    while (this.current && this.time >= this.current.endsAt) this.completeJob();
    const simDt = Math.min(dt, 0.1);
    for (const session of [this.session, this.visitor?.session]) {
      if (session) this.stepSession(session, simDt);
    }
    // Playtime counts only while the page is being used (at most 1 s per frame).
    this.playtimeAccum += Math.min(dt, 1);
    if (this.playtimeAccum >= PLAYTIME_STEP) {
      const step = this.playtimeAccum;
      this.playtimeAccum = 0;
      this.run((ctx) => Economy.tickPlaytime(ctx, step));
    }
    const session = this.session;
    if (session && isEngineActive(session.sim) && this.time - session.lastPersist > PERSIST_SECONDS) {
      this.persistSession();
    }
    this.sinceSave += dt;
    if ((this.savePending && this.sinceSave > 1.5) || this.sinceSave > AUTOSAVE_SECONDS) this.save();
  }

  private stepSession(session: EngineSession, dt: number): void {
    const sim = session.sim;
    if (session.dyno) {
      this.stepDyno(session, dt);
    } else if (isEngineActive(sim)) {
      sim.update(dt, { throttle: session.throttle, launch: session.launch });
    } else {
      sim.restCool(dt);
    }
    const events = sim.drainEvents();
    if (events.length > 0) {
      this.emit("sim", { visitor: session.visitor, events });
      for (const event of events) {
        if (event.t === "Failure" && !session.visitor) {
          this.notify("Failure", sim.s.failure ?? "The engine failed.");
          this.run((ctx) => Economy.stat(ctx, "failures", 1));
          this.persistSession();
        }
      }
    }
  }

  // ----- dyno ------------------------------------------------------------------------

  dynoCooldown(): number {
    return Math.max(0, this.dynoCooldownUntil - this.time);
  }

  private runDyno(session: EngineSession | undefined, build: Build | undefined): Outcome {
    if (!session || !build) return [false, "No build selected."];
    if (session.dyno) return [false, "A dyno run is already in progress."];
    if (!session.visitor && this.hasWork()) return [false, "Wait for the installation work to finish."];
    const sim = session.sim;
    if (!sim.spec.canStart) return [false, sim.spec.blockers[0] ?? "The engine is not fully assembled."];
    if (sim.s.failed) return [false, "The engine is broken. Repair it first."];
    const wait = this.dynoCooldown();
    if (wait > 0) return [false, `The dyno is cooling down (${Math.ceil(wait)} s).`];
    session.throttle = 0;
    session.dyno = Dyno.create(sim);
    session.dynoTuneSlot = build.activeTune;
    session.lastPhase = undefined;
    this.emit("dyno", {
      kind: "start",
      startRpm: session.dyno.startRpm,
      endRpm: session.dyno.endRpm,
      redline: sim.spec.engine.redline,
      visitor: session.visitor,
    });
    return [true, undefined];
  }

  private stepDyno(session: EngineSession, dt: number): void {
    const run = session.dyno as Dyno.DynoRun;
    Dyno.update(run, dt);
    const samples = Dyno.takeNewSamples(run);
    if (run.phase !== session.lastPhase || samples.length > 0) {
      session.lastPhase = run.phase;
      this.emit("dyno", { kind: "progress", phase: run.phase, target: run.target, samples, visitor: session.visitor });
    }
    if (run.phase === "Done" || run.phase === "Aborted") this.finishDyno(session);
  }

  private finishDyno(session: EngineSession): void {
    const run = session.dyno as Dyno.DynoRun;
    session.dyno = undefined;
    session.sim.thermalScale = 1;
    this.dynoCooldownUntil = this.time + Progression.DYNO_COOLDOWN;
    const result = run.result as Dyno.DynoResult;
    let summary: ResultSummary | undefined;
    let reward = 0;
    let newRecords: Board[] = [];
    if (session.visitor) {
      if (result.valid && this.visitor) {
        summary = BuildOps.summarize(result, 0, this.clock(), "Visitor run");
      }
    } else {
      this.persistSession();
      if (result.valid) {
        this.run((ctx) => {
          const build = BuildOps.get(ctx, session.buildId);
          if (!build) return;
          const label = build.tuneNames[session.dynoTuneSlot] ?? "Run";
          summary = BuildOps.summarize(result, session.dynoTuneSlot, ctx.now, label);
          reward = Economy.dynoPayout(ctx, build.engineId, build.bestResult?.peakHp ?? 0, {
            peakHp: result.peakHp,
            peakTorque: result.peakTorque,
            maxBoost: result.maxBoost,
            maxRpm: result.maxRpm,
            naturallyAspirated: result.naturallyAspirated,
            diesel: result.diesel,
            stockBlock: result.stockBlock,
          });
          summary.reward = reward;
          BuildOps.recordResult(ctx, build, summary);
          newRecords = this.submitLeaderboards(ctx, build, result);
        });
      }
    }
    this.emit("dyno", {
      kind: "result",
      valid: result.valid,
      reason: result.invalidReason,
      summary,
      reward,
      damageTaken: result.damageTaken,
      failure: result.failure,
      visitor: session.visitor,
      newRecords,
    });
  }

  /** Boards a result qualifies for. */
  static boardsFor(result: { naturallyAspirated: boolean; stockBlock: boolean; diesel: boolean }): Board[] {
    const list: Board[] = ["Overall"];
    if (result.naturallyAspirated) list.push("NA");
    if (result.stockBlock) list.push("StockBlock");
    if (result.diesel) list.push("Diesel");
    return list;
  }

  /** Local leaderboards: the best builds on this computer, one entry per build. */
  private submitLeaderboards(ctx: Ctx, build: Build, result: Dyno.DynoResult): Board[] {
    if (!result.valid || !(result.peakHp > 0) || result.peakHp > Profile.MAX_PLAUSIBLE_HP) return [];
    const records: Board[] = [];
    for (const board of Game.boardsFor(result)) {
      const list = this.profile.leaderboards[board];
      const entry: BoardEntry = {
        hp: result.peakHp,
        torque: result.peakTorque,
        engineId: build.engineId,
        buildName: build.name,
        time: ctx.now,
      };
      const top = list[0];
      // Entries are keyed by build name + engine (build ids are not shown and may be reused after deletion).
      const index = list.findIndex((e) => e.buildName === build.name && e.engineId === build.engineId);
      if (index >= 0) {
        if (list[index].hp >= entry.hp) continue;
        list.splice(index, 1);
      }
      list.push(entry);
      list.sort((a, b) => b.hp - a.hp);
      list.length = Math.min(list.length, Profile.BOARD_SIZE);
      if (list.includes(entry) && (!top || entry.hp > top.hp)) records.push(board);
      ctx.dirty.leaderboards = true;
    }
    return records;
  }

  // ----- visitor stand ---------------------------------------------------------------

  loadShareCode(code: unknown): Outcome<Build> {
    if (this.visitor?.session.dyno) return [false, "Wait for the visitor's dyno run to finish."];
    const decoded = Share.decode(code, this.clock());
    if (!decoded[0]) return decoded;
    const build = decoded[1];
    const spec = BuildModel.derive(build.engineId, build.installed);
    const sim = new EngineSimulation(spec, BuildOps.activeTune(build), { authoritative: true });
    this.visitor = {
      build,
      session: {
        visitor: true,
        buildId: build.id,
        sim,
        throttle: 0,
        launch: false,
        dyno: undefined,
        dynoTuneSlot: 0,
        lastPhase: undefined,
        lastPersist: this.time,
      },
    };
    this.setFocus("visitor");
    return [true, build];
  }

  leaveVisitor(): void {
    if (!this.visitor) return;
    this.visitor = undefined;
    this.setFocus("own");
  }

  setFocus(focus: "own" | "visitor"): void {
    const next = focus === "visitor" && this.visitor ? "visitor" : "own";
    if (next === this.focus) return;
    const previous = this.focused();
    if (previous && !previous.dyno) {
      previous.throttle = 0;
      previous.launch = false;
    }
    this.focus = next;
    this.emit("focus", next);
  }

  // ----- requests ----------------------------------------------------------------------

  /** The single entry point for player actions. */
  request(action: string, payload: unknown = {}): Response {
    const handler = Object.prototype.hasOwnProperty.call(HANDLERS, action) ? HANDLERS[action] : undefined;
    if (!handler) return { ok: false, reason: "Unknown request." };
    if (!isPlainObject(payload) || Object.keys(payload).length > 16) return { ok: false, reason: "Invalid request data." };
    let result: Outcome<unknown>;
    try {
      result = handler(this, payload);
    } catch (err) {
      console.error(`[request] ${action} failed`, err);
      return { ok: false, reason: "Something went wrong. Please try again." };
    }
    return result[0] ? { ok: true, data: result[1] } : { ok: false, reason: result[1] };
  }

  // Handlers that need private state.

  /** @internal */ _install(slot: unknown, partId: unknown, autoBuy: boolean): Outcome {
    const allowed = this.ownStandAllowed();
    if (!allowed[0]) return allowed;
    // Check capacity before planning: planning may buy the part.
    if (this.queue.length >= MAX_QUEUE) return [false, "Too many jobs queued. Wait for the current work to finish."];
    return this.run((ctx) => {
      const build = BuildOps.active(ctx);
      if (!build) return [false, "Select a build first."];
      const plan = BuildOps.planInstall(ctx, build, this.projected(build), slot, partId, autoBuy);
      if (!plan[0]) return plan;
      return this.enqueue([plan[1]]);
    });
  }

  /** @internal */ _remove(slot: unknown): Outcome {
    const allowed = this.ownStandAllowed();
    if (!allowed[0]) return allowed;
    return this.run((ctx) => {
      const build = BuildOps.active(ctx);
      if (!build) return [false, "Select a build first."];
      const plan = BuildOps.planRemove(ctx, build, this.projected(build), slot);
      if (!plan[0]) return plan;
      return this.enqueue([plan[1]]);
    });
  }

  /** @internal */ _assembleStock(): Outcome {
    const allowed = this.ownStandAllowed();
    if (!allowed[0]) return allowed;
    return this.run((ctx) => {
      const build = BuildOps.active(ctx);
      if (!build) return [false, "Select a build first."];
      const view = this.projected(build);
      const plans: Plan[] = [];
      for (const item of BuildOps.stockOrder(ctx, build, view)) {
        const plan = BuildOps.planInstall(ctx, build, view, item.slot, item.partId, false);
        if (plan[0]) {
          BuildOps.project(view, plan[1]);
          plans.push(plan[1]);
        }
      }
      if (plans.length === 0) return [false, "Every slot with a factory part is already filled."];
      return this.enqueue(plans);
    });
  }

  /** @internal */ _teardown(): Outcome {
    const allowed = this.ownStandAllowed();
    if (!allowed[0]) return allowed;
    return this.run((ctx) => {
      const build = BuildOps.active(ctx);
      if (!build) return [false, "Select a build first."];
      const view = this.projected(build);
      const plans: Plan[] = [];
      for (const slot of BuildOps.teardownOrder(build, view)) {
        const plan = BuildOps.planRemove(ctx, build, view, slot);
        if (plan[0]) {
          BuildOps.project(view, plan[1]);
          plans.push(plan[1]);
        }
      }
      if (plans.length === 0) return [false, "Only the bare block is left."];
      return this.enqueue(plans);
    });
  }

  /** @internal */ _cancelJobs(): Outcome {
    if (!this.hasWork()) return [false, "No work in progress."];
    this.cancelAllJobs();
    return [true, undefined];
  }

  private ownStandAllowed(): Outcome {
    if (this.focus === "visitor") return [false, "You are looking at a visitor's build. Go back to your own stand first."];
    return this.workAllowed();
  }

  /** @internal */ _startEngine(): Outcome {
    const session = this.focused();
    if (!session) return [false, "No build selected."];
    if (session.dyno) return [false, "The dyno is controlling the engine."];
    if (!session.visitor && this.hasWork()) return [false, "Wait for the installation work to finish."];
    const started = session.sim.start();
    if (!started[0]) return [false, started[1] ?? "The engine will not start."];
    if (!session.visitor) {
      this.run((ctx) => {
        Economy.stat(ctx, "starts", 1);
        Economy.progress(ctx, "start", 1);
      });
    }
    return [true, undefined];
  }

  /** @internal */ _stopEngine(): Outcome {
    const session = this.focused();
    if (!session) return [false, "No build selected."];
    if (session.dyno) return [false, "Abort the dyno run to stop the engine."];
    session.sim.stop();
    session.throttle = 0;
    if (!session.visitor) this.persistSession();
    return [true, undefined];
  }

  /** @internal */ _repair(rebuild: boolean): Outcome {
    const session = this.session;
    if (this.focus === "visitor") return [false, "Go back to your own stand first."];
    if (session && (session.dyno || isEngineActive(session.sim))) return [false, "Stop the engine first."];
    this.persistSession();
    const result = this.run((ctx): Outcome => {
      const build = BuildOps.active(ctx);
      if (!build) return [false, "No build selected."];
      return rebuild ? BuildOps.rebuild(ctx, build) : BuildOps.repair(ctx, build);
    });
    if (result[0] && session) {
      if (rebuild) session.sim.wear = 0;
      else session.sim.repair();
      this.persistSession();
    }
    return result;
  }

  /** @internal */ _runDyno(): Outcome {
    if (this.focus === "visitor" && this.visitor) return this.runDyno(this.visitor.session, this.visitor.build);
    return this.runDyno(this.session, this.activeBuild());
  }

  /** @internal */ _abortDyno(): Outcome {
    const session = this.focused();
    if (!session || !session.dyno) return [false, "No dyno run in progress."];
    Dyno.abort(session.dyno, "Run aborted.");
    return [true, undefined];
  }

  /** @internal */ _tuneLocked(): Outcome {
    if (this.focus === "visitor") return [false, "Visitor builds cannot be retuned. Copy the tune to your own build instead."];
    if (this.session?.dyno) return [false, "Tune changes are locked during a dyno run."];
    return [true, undefined];
  }

  /** @internal */ _copyVisitorTune(): Outcome {
    const visitor = this.visitor;
    if (!visitor) return [false, "Load a build code first."];
    if (this.session?.dyno) return [false, "Tune changes are locked during a dyno run."];
    return this.run((ctx): Outcome => {
      const build = BuildOps.active(ctx);
      if (!build) return [false, "Select a build first."];
      if (build.engineId !== visitor.build.engineId) {
        return [false, `This tune is for the ${ENGINE_BY_ID[visitor.build.engineId].name}. Select a build with that engine.`];
      }
      build.tunes[build.activeTune] = Ecu.sanitize(build.engineId, BuildOps.activeTune(visitor.build));
      BuildOps.markBuild(ctx, build);
      Economy.note(ctx, "Info", `Copied the visitor's tune into "${build.tuneNames[build.activeTune]}" on ${build.name}.`);
      return [true, undefined];
    });
  }

  /** Live condition of the focused engine for the UI. */
  details(): {
    health: Damage.Health;
    wear: number;
    warnings: string[];
    causes: Record<string, string>;
    failed: boolean;
    failure?: string;
    dyno: boolean;
  } | undefined {
    const session = this.focused();
    if (!session) return undefined;
    const sim = session.sim;
    return {
      health: sim.health,
      wear: sim.wear,
      warnings: sim.activeWarnings(),
      causes: { ...sim.damageCause },
      failed: sim.s.failed,
      failure: sim.s.failure,
      dyno: session.dyno !== undefined,
    };
  }
}

// ---------------------------------------------------------------------------
// Request handlers
// ---------------------------------------------------------------------------

type Payload = Record<string, unknown>;
type Handler = (game: Game, p: Payload) => Outcome<unknown>;

function withBuild(game: Game, fn: (ctx: Ctx, build: Build) => Outcome<unknown>): Outcome<unknown> {
  return game.run((ctx) => {
    const build = BuildOps.active(ctx);
    if (!build) return [false, "Select a build first."];
    return fn(ctx, build);
  });
}

function settingsPatch(ctx: Ctx, p: Payload): Outcome {
  const settings = ctx.profile.settings;
  if (p.fastInstall !== undefined) {
    if (typeof p.fastInstall !== "boolean") return [false, "Invalid setting."];
    settings.fastInstall = p.fastInstall;
  }
  if (p.units !== undefined) {
    if (p.units !== "Metric" && p.units !== "Imperial") return [false, "Invalid units."];
    settings.units = p.units;
  }
  if (p.graphics !== undefined) {
    if (p.graphics !== "High" && p.graphics !== "Low") return [false, "Invalid setting."];
    settings.graphics = p.graphics;
  }
  for (const key of ["showHints", "reducedMotion", "sandbox"] as const) {
    const value = p[key];
    if (value !== undefined) {
      if (typeof value !== "boolean") return [false, "Invalid setting."];
      settings[key] = value;
    }
  }
  if (p.volumes !== undefined) {
    if (!isPlainObject(p.volumes)) return [false, "Invalid volumes."];
    const entries = Object.entries(p.volumes);
    for (const [key, value] of entries) {
      if (!(Profile.VOLUME_KEYS as readonly string[]).includes(key) || !validNumber(value, 0, 1)[0]) {
        return [false, "Invalid volume."];
      }
    }
    for (const [key, value] of entries) settings.volumes[key as Profile.VolumeKey] = value as number;
  }
  ctx.dirty.settings = true;
  return [true, undefined];
}

const HANDLERS: Record<string, Handler> = {
  BuyEngine: (game, p) =>
    game.run((ctx): Outcome => {
      const bought = Economy.buyEngine(ctx, p.engineId);
      if (!bought[0]) return bought;
      // A new engine goes straight onto the stand when nothing is running there.
      if (ctx.profile.buildOrder.length < Progression.MAX_BUILDS && game.workAllowed()[0] && !game.hasWork()) {
        BuildOps.create(ctx, p.engineId);
      }
      return [true, undefined];
    }),
  BuyPart: (game, p) =>
    game.run((ctx) => {
      const build = BuildOps.active(ctx);
      const engineId = typeof p.engineId === "string" ? p.engineId : build?.engineId;
      return Economy.buyPart(ctx, p.partId, engineId);
    }),
  Install: (game, p) => game._install(p.slot, p.partId, p.autoBuy === true),
  Remove: (game, p) => game._remove(p.slot),
  AssembleStock: (game) => game._assembleStock(),
  Teardown: (game) => game._teardown(),
  CancelJobs: (game) => game._cancelJobs(),

  NewBuild: (game, p) => {
    const allowed = game.workAllowed();
    if (!allowed[0]) return allowed;
    if (game.hasWork()) return [false, "Wait for the installation work to finish."];
    return game.run((ctx) => {
      const created = BuildOps.create(ctx, p.engineId, p.name);
      return created[0] ? [true, created[1].id] : created;
    });
  },
  SelectBuild: (game, p) => {
    const allowed = game.workAllowed();
    if (!allowed[0]) return allowed;
    game.setFocus("own");
    return game.run((ctx) => BuildOps.select(ctx, p.buildId));
  },
  RenameBuild: (game, p) => game.run((ctx) => BuildOps.rename(ctx, p.buildId, p.name)),
  DuplicateBuild: (game, p) => {
    const allowed = game.workAllowed();
    if (!allowed[0]) return allowed;
    return game.run((ctx) => {
      const done = BuildOps.duplicate(ctx, p.buildId);
      return done[0] ? [true, done[1].id] : done;
    });
  },
  DeleteBuild: (game, p) => {
    if (game.profile.activeBuild === p.buildId) {
      const allowed = game.workAllowed();
      if (!allowed[0]) return allowed;
    }
    if (game.profile.buildOrder.length <= 1) return [false, "Keep at least one build. Create another one first."];
    return game.run((ctx) => BuildOps.remove(ctx, p.buildId));
  },
  Paint: (game, p) => {
    if (game.focus === "visitor") return [false, "Go back to your own stand to paint."];
    return withBuild(game, (ctx, build) => BuildOps.paint(ctx, build.id, p.zone, p.color, p.finish));
  },

  StartEngine: (game) => game._startEngine(),
  StopEngine: (game) => game._stopEngine(),
  Repair: (game) => game._repair(false),
  Rebuild: (game) => game._repair(true),
  RunDyno: (game) => game._runDyno(),
  AbortDyno: (game) => game._abortDyno(),

  TunePatch: (game, p) => {
    const locked = game._tuneLocked();
    if (!locked[0]) return locked;
    return withBuild(game, (ctx, build) => BuildOps.patchTune(ctx, build, p.patch));
  },
  SelectTune: (game, p) => {
    const locked = game._tuneLocked();
    if (!locked[0]) return locked;
    return withBuild(game, (ctx, build) => BuildOps.selectTune(ctx, build, p.slot));
  },
  RenameTune: (game, p) => withBuild(game, (ctx, build) => BuildOps.renameTune(ctx, build, p.slot, p.name)),
  CopyTune: (game, p) => {
    const locked = game._tuneLocked();
    if (!locked[0]) return locked;
    return withBuild(game, (ctx, build) => BuildOps.copyTune(ctx, build, p.from, p.to));
  },
  ResetTune: (game) => {
    const locked = game._tuneLocked();
    if (!locked[0]) return locked;
    return withBuild(game, (ctx, build) => BuildOps.resetTune(ctx, build));
  },

  ClaimDaily: (game) => game.run((ctx) => Economy.claimDaily(ctx)),
  ClaimChallenge: (game, p) => game.run((ctx) => Economy.claimChallenge(ctx, p.id)),
  SetSettings: (game, p) => game.run((ctx) => settingsPatch(ctx, p)),
  SetWorkshop: (game, p) => game.run((ctx) => Economy.setWorkshop(ctx, p.key, p.value)),

  ShareCode: (game) => {
    const build = game.activeBuild();
    if (!build) return [false, "Select a build first."];
    return [true, Share.encode(build)];
  },
  LoadShareCode: (game, p) => {
    const loaded = game.loadShareCode(p.code);
    return loaded[0] ? [true, loaded[1].name] : loaded;
  },
  LeaveVisitor: (game) => {
    if (game.visitor?.session.dyno) return [false, "Wait for the visitor's dyno run to finish."];
    game.leaveVisitor();
    return [true, undefined];
  },
  Focus: (game, p) => {
    if (p.focus !== "own" && p.focus !== "visitor") return [false, "Invalid request."];
    if (p.focus === "visitor" && !game.visitor) return [false, "Load a build code first."];
    game.setFocus(p.focus);
    return [true, undefined];
  },
  CopyVisitorTune: (game) => game._copyVisitorTune(),
};

export const ACTIONS = Object.keys(HANDLERS).sort();
