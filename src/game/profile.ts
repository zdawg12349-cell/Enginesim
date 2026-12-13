// Player profile: schema, defaults, migration and sanitising.
//
// Saved data is never trusted: every load (and every imported save file or
// share code) goes through `sanitize`/`sanitizeBuild`, which repair types and
// ranges, drop unknown ids and re-derive whatever can be derived. A corrupted
// or hand-edited save therefore loads as a valid, if partly reset, profile.

import { ENGINES, getEngine } from "../data/engines";
import { getPart, ownershipKey, priceFor } from "../data/parts";
import { SLOTS } from "../data/slots";
import * as Progression from "../data/progression";
import type { WorkshopLook } from "../data/progression";
import * as Ecu from "../sim/ecu";
import * as Damage from "../sim/damage";
import { clamp } from "../util/math";
import { displayName, finite, isPlainObject } from "../util/validate";

export const VERSION = 3;

export const STAT_KEYS = [
  "starts",
  "dynoRuns",
  "bestHp",
  "bestHpNA",
  "bestHpStock",
  "bestTorqueDiesel",
  "buildsCompleted",
  "partsInstalled",
  "enginesOwned",
  "failures",
  "repairs",
  "tuneEdits",
  "maxBoost",
  "maxDynoRpm",
  "playtime",
  "moneyEarned",
] as const;
export type StatKey = (typeof STAT_KEYS)[number];
export type Stats = Record<StatKey, number>;

export const VOLUME_KEYS = ["master", "engine", "exhaust", "turbo", "mechanical", "ui"] as const;
export type VolumeKey = (typeof VOLUME_KEYS)[number];

export type Units = "Metric" | "Imperial";

export interface Settings {
  fastInstall: boolean;
  units: Units;
  volumes: Record<VolumeKey, number>;
  showHints: boolean;
  reducedMotion: boolean;
  graphics: "High" | "Low";
  /** Unlimited money (on by default): purchases are free and every engine is
   *  unlocked. The real balance is kept, and the normal career economy comes
   *  back when this is switched off. */
  sandbox: boolean;
}

/** [rpm, hp, torque (Nm), boost (kPa)] */
export type CurvePoint = [number, number, number, number];

export interface ResultSummary {
  peakHp: number;
  peakHpRpm: number;
  peakTorque: number;
  peakTorqueRpm: number;
  maxBoost: number;
  maxEgt: number;
  minLambda: number;
  knockSeconds: number;
  time: number;
  tuneSlot: number;
  reward: number;
  naturallyAspirated: boolean;
  stockBlock: boolean;
  diesel: boolean;
  label: string;
  curve: CurvePoint[];
}

export interface PaintEntry {
  color: string;
  finish: string;
}

export interface Build {
  id: string;
  name: string;
  engineId: string;
  installed: Record<string, string>;
  tunes: Ecu.Tune[];
  tuneNames: string[];
  /** 0-based index into tunes. */
  activeTune: number;
  lastRunTune?: Ecu.Tune;
  health: Damage.Health;
  wear: number;
  paint: Record<string, PaintEntry>;
  bestResult?: ResultSummary;
  results: ResultSummary[];
  completedOnce: boolean;
  created: number;
  updated: number;
}

export interface Challenges {
  day: number;
  progress: Record<string, number>;
  completed: Record<string, boolean>;
  claimed: Record<string, boolean>;
}

export interface DynoHistoryEntry {
  engineId: string;
  hp: number;
  time: number;
}

/** One entry of a local leaderboard (best runs on this computer). */
export interface BoardEntry {
  hp: number;
  torque: number;
  engineId: string;
  buildName: string;
  time: number;
}

export const BOARDS = ["Overall", "NA", "StockBlock", "Diesel"] as const;
export type Board = (typeof BOARDS)[number];
export const BOARD_NAMES: Record<Board, string> = {
  Overall: "Overall Power",
  NA: "Naturally Aspirated",
  StockBlock: "Stock Block",
  Diesel: "Diesel",
};
export const BOARD_SIZE = 10;
export const MAX_PLAUSIBLE_HP = 5000;

export interface Profile {
  version: number;
  money: number;
  ownedEngines: Record<string, boolean>;
  ownedParts: Record<string, boolean>;
  builds: Record<string, Build>;
  buildOrder: string[];
  activeBuild?: string;
  nextBuildId: number;
  stats: Stats;
  daily: { lastClaimDay: number; streak: number };
  challenges: Challenges;
  achievements: Record<string, boolean>;
  /** Best dyno power per engine type (survives build deletion/duplication). */
  engineBest: Record<string, number>;
  /** Recent paid runs, newest first: repeats of the same result pay less. */
  dynoHistory: DynoHistoryEntry[];
  leaderboards: Record<Board, BoardEntry[]>;
  playtimeAccum: number;
  lastOnline: number;
  created: number;
  settings: Settings;
  workshop: WorkshopLook;
}

const has = (o: object, k: string): boolean => Object.prototype.hasOwnProperty.call(o, k);

function num(v: unknown, fallback: number, lo: number, hi: number): number {
  return finite(v) ? clamp(v, lo, hi) : fallback;
}

function int(v: unknown, fallback: number, lo: number, hi: number): number {
  return Math.floor(num(v, fallback, lo, hi));
}

// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u001f\u007f]/;

function str(v: unknown, fallback: string, maxLength: number): string {
  if (typeof v === "string" && v.length > 0 && v.length <= maxLength && !CONTROL.test(v) && !/[<>]/.test(v)) return v;
  return fallback;
}

/** Own enumerable entries of an object from untrusted data ([] for anything else). */
function entries(v: unknown): [string, unknown][] {
  return isPlainObject(v) ? Object.entries(v) : [];
}

export function defaultSettings(): Settings {
  const volumes = {} as Record<VolumeKey, number>;
  for (const key of VOLUME_KEYS) volumes[key] = key === "master" ? 0.8 : 1;
  return { fastInstall: false, units: "Metric", volumes, showHints: true, reducedMotion: false, graphics: "High", sandbox: true };
}

function emptyBoards(): Record<Board, BoardEntry[]> {
  return { Overall: [], NA: [], StockBlock: [], Diesel: [] };
}

export function newStats(): Stats {
  const stats = {} as Stats;
  for (const key of STAT_KEYS) stats[key] = 0;
  return stats;
}

export function create(now: number): Profile {
  return {
    version: VERSION,
    money: Progression.START_MONEY,
    ownedEngines: {},
    ownedParts: {},
    builds: {},
    buildOrder: [],
    activeBuild: undefined,
    nextBuildId: 1,
    stats: newStats(),
    daily: { lastClaimDay: -1, streak: 0 },
    challenges: { day: -1, progress: {}, completed: {}, claimed: {} },
    achievements: {},
    engineBest: {},
    dynoHistory: [],
    leaderboards: emptyBoards(),
    playtimeAccum: 0,
    lastOnline: now,
    created: now,
    settings: defaultSettings(),
    workshop: Progression.defaultWorkshop(),
  };
}

// ---------------------------------------------------------------------------
// Builds
// ---------------------------------------------------------------------------

export function newBuild(id: string, engineId: string, name: string, now: number): Build {
  const engine = getEngine(engineId);
  if (!engine) throw new Error("unknown engine " + engineId);
  const tunes: Ecu.Tune[] = [];
  for (let i = 0; i < Progression.TUNE_SLOTS; i++) tunes.push(Ecu.defaultTune(engineId));
  return {
    id,
    name,
    engineId,
    installed: { Block: engine.stock.Block },
    tunes,
    tuneNames: Progression.DEFAULT_TUNE_NAMES.slice(0, Progression.TUNE_SLOTS),
    activeTune: 0,
    lastRunTune: undefined,
    health: Damage.newHealth(),
    wear: 0,
    paint: {},
    bestResult: undefined,
    results: [],
    completedOnce: false,
    created: now,
    updated: now,
  };
}

const RESULT_FIELDS = [
  "peakHp",
  "peakHpRpm",
  "peakTorque",
  "peakTorqueRpm",
  "maxBoost",
  "maxEgt",
  "minLambda",
  "knockSeconds",
  "time",
  "tuneSlot",
  "reward",
] as const;

/** A stored dyno result summary (curve downsampled for comparison graphs). */
export function sanitizeResult(r: unknown): ResultSummary | undefined {
  if (!isPlainObject(r)) return undefined;
  const out = {} as Record<(typeof RESULT_FIELDS)[number], number>;
  for (const key of RESULT_FIELDS) out[key] = num(r[key], 0, -1e6, 1e10);
  if (out.peakHp <= 0 || out.peakHp > 20000) return undefined;
  const curve: CurvePoint[] = [];
  if (Array.isArray(r.curve)) {
    for (const p of r.curve.slice(0, 64)) {
      if (Array.isArray(p) && finite(p[0]) && finite(p[1]) && finite(p[2])) {
        curve.push([
          clamp(p[0], 0, 20000),
          clamp(p[1], -1000, 20000),
          clamp(p[2], -2000, 20000),
          finite(p[3]) ? clamp(p[3], -100, 1000) : 0,
        ]);
      }
    }
  }
  return {
    ...out,
    tuneSlot: clamp(Math.floor(out.tuneSlot), 0, Progression.TUNE_SLOTS - 1),
    naturallyAspirated: r.naturallyAspirated === true,
    stockBlock: r.stockBlock === true,
    diesel: r.diesel === true,
    label: str(r.label, "Run", 40),
    curve,
  };
}

/** Installed parts from untrusted data: only known parts in their own slot. */
export function sanitizeInstalled(raw: unknown, engineId: string): Record<string, string> {
  const engine = getEngine(engineId);
  const installed: Record<string, string> = {};
  if (!engine) return installed;
  if (isPlainObject(raw)) {
    for (const slot of SLOTS) {
      const part = getPart(raw[slot.key]);
      if (part && part.slot === slot.key) installed[slot.key] = part.id;
    }
  }
  if (!installed.Block) installed.Block = engine.stock.Block;
  return installed;
}

export function sanitizePaint(raw: unknown): Record<string, PaintEntry> {
  const paint: Record<string, PaintEntry> = {};
  if (!isPlainObject(raw)) return paint;
  for (const zone of Progression.PAINT_ZONES) {
    const entry = raw[zone];
    if (
      isPlainObject(entry) &&
      typeof entry.color === "string" &&
      has(Progression.PAINT_BY_ID, entry.color) &&
      typeof entry.finish === "string" &&
      Progression.PAINT_FINISHES.includes(entry.finish)
    ) {
      paint[zone] = { color: entry.color, finish: entry.finish };
    }
  }
  return paint;
}

export function sanitizeBuild(raw: unknown, id: string, now: number): Build | undefined {
  if (!isPlainObject(raw)) return undefined;
  const engine = getEngine(raw.engineId);
  if (!engine) return undefined;
  const build = newBuild(id, engine.id, str(raw.name, engine.name, 32), now);
  build.installed = sanitizeInstalled(raw.installed, engine.id);
  if (Array.isArray(raw.tunes)) {
    for (let i = 0; i < Progression.TUNE_SLOTS; i++) build.tunes[i] = Ecu.sanitize(engine.id, raw.tunes[i]);
  }
  if (Array.isArray(raw.tuneNames)) {
    for (let i = 0; i < Progression.TUNE_SLOTS; i++) {
      const [ok, name] = displayName(raw.tuneNames[i]);
      if (ok) build.tuneNames[i] = name;
    }
  }
  build.activeTune = int(raw.activeTune, 0, 0, Progression.TUNE_SLOTS - 1);
  build.lastRunTune = isPlainObject(raw.lastRunTune) ? Ecu.sanitize(engine.id, raw.lastRunTune) : undefined;
  build.health = Damage.sanitizeHealth(raw.health);
  build.wear = num(raw.wear, 0, 0, 100);
  build.completedOnce = raw.completedOnce === true;
  build.created = num(raw.created, now, 0, 1e11);
  build.updated = num(raw.updated, now, 0, 1e11);
  build.paint = sanitizePaint(raw.paint);
  build.bestResult = sanitizeResult(raw.bestResult);
  const results: ResultSummary[] = [];
  if (Array.isArray(raw.results)) {
    for (const item of raw.results.slice(0, Progression.MAX_RESULTS_PER_BUILD)) {
      const r = sanitizeResult(item);
      if (r) results.push(r);
    }
  }
  build.results = results;
  // The best result is never worse than one still in the history.
  for (const r of results) {
    if (!build.bestResult || r.peakHp > build.bestResult.peakHp) build.bestResult = r;
  }
  return build;
}

// ---------------------------------------------------------------------------
// Whole profile
// ---------------------------------------------------------------------------

/** Upgrades older save layouts. Returns a new object; the input is not changed. */
export function migrate(raw: Record<string, unknown>): Record<string, unknown> {
  const out = { ...raw };
  let version = finite(out.version) ? out.version : 1;
  if (version < 2) {
    // v1 stored owned parts as an array of keys.
    if (Array.isArray(out.ownedParts)) {
      const map: Record<string, boolean> = {};
      for (const key of out.ownedParts) if (typeof key === "string") map[key] = true;
      out.ownedParts = map;
    }
    version = 2;
  }
  if (version < 3) {
    // v3 (browser edition): tune slots are 0-based.
    if (isPlainObject(out.builds)) {
      const builds: Record<string, unknown> = {};
      for (const [id, b] of Object.entries(out.builds)) {
        if (isPlainObject(b)) {
          const copy: Record<string, unknown> = { ...b };
          if (finite(copy.activeTune)) copy.activeTune = copy.activeTune - 1;
          builds[id] = copy;
        }
      }
      out.builds = builds;
    }
    version = 3;
  }
  out.version = version;
  return out;
}

const BUILD_ID = /^b\d{1,9}$/;
const OWNED_PART = /^([A-Za-z0-9_]+)\|([A-Za-z0-9_*]+)$/;
const WORKSHOP_OWNED = /^([A-Za-z]+):([A-Za-z0-9]+)$/;

function sanitizeBoardEntry(raw: unknown): BoardEntry | undefined {
  if (!isPlainObject(raw)) return undefined;
  const engine = getEngine(raw.engineId);
  if (!engine || !finite(raw.hp) || raw.hp <= 0 || raw.hp > MAX_PLAUSIBLE_HP) return undefined;
  return {
    hp: raw.hp,
    torque: num(raw.torque, 0, 0, 1e5),
    engineId: engine.id,
    buildName: str(raw.buildName, engine.name, 32),
    time: num(raw.time, 0, 0, 1e11),
  };
}

export function sanitize(input: unknown, now: number): Profile {
  const out = create(now);
  // New player (or unreadable data): defaults, plus the starter engine below.
  const raw = migrate(isPlainObject(input) ? input : { version: VERSION });
  out.money = num(raw.money, Progression.START_MONEY, 0, Progression.MAX_MONEY);
  for (const [id, owned] of entries(raw.ownedEngines)) {
    if (owned === true && getEngine(id)) out.ownedEngines[id] = true;
  }
  for (const [key, owned] of entries(raw.ownedParts)) {
    if (owned !== true || key.length > 64) continue;
    const m = OWNED_PART.exec(key);
    if (m && getPart(m[1]) && (m[2] === "*" || getEngine(m[2]))) out.ownedParts[key] = true;
  }
  // Builds, keyed by id, ordered by buildOrder.
  const order: string[] = [];
  if (isPlainObject(raw.builds) && Array.isArray(raw.buildOrder)) {
    const builds = raw.builds;
    for (const id of raw.buildOrder) {
      if (typeof id !== "string" || !BUILD_ID.test(id) || has(out.builds, id)) continue;
      if (order.length >= Progression.MAX_BUILDS) break;
      const build = has(builds, id) ? sanitizeBuild(builds[id], id, now) : undefined;
      if (build) {
        out.builds[id] = build;
        order.push(id);
      }
    }
  }
  out.buildOrder = order;
  out.activeBuild =
    typeof raw.activeBuild === "string" && has(out.builds, raw.activeBuild) ? raw.activeBuild : order[0];
  out.nextBuildId = int(raw.nextBuildId, order.length + 1, 1, 1e9);
  // Never reuse an id that is still present.
  for (const id of order) {
    const n = Number(id.slice(1));
    if (n >= out.nextBuildId) out.nextBuildId = n + 1;
  }
  if (isPlainObject(raw.stats)) {
    const stats = raw.stats;
    for (const key of STAT_KEYS) out.stats[key] = num(stats[key], 0, 0, 1e12);
  }
  out.stats.enginesOwned = Object.keys(out.ownedEngines).length;
  if (isPlainObject(raw.daily)) {
    out.daily.lastClaimDay = int(raw.daily.lastClaimDay, -1, -1, 1e7);
    out.daily.streak = int(raw.daily.streak, 0, 0, 1e6);
  }
  if (isPlainObject(raw.challenges)) {
    const c = raw.challenges;
    out.challenges.day = int(c.day, -1, -1, 1e7);
    for (const [id, value] of entries(c.progress)) {
      if (has(Progression.CHALLENGE_BY_ID, id)) out.challenges.progress[id] = num(value, 0, 0, 1e12);
    }
    for (const key of ["completed", "claimed"] as const) {
      for (const [id, value] of entries(c[key])) {
        if (value === true && has(Progression.CHALLENGE_BY_ID, id)) out.challenges[key][id] = true;
      }
    }
  }
  for (const [id, value] of entries(raw.achievements)) {
    if (value === true && has(Progression.ACHIEVEMENT_BY_ID, id)) out.achievements[id] = true;
  }
  for (const [id, hp] of entries(raw.engineBest)) {
    if (getEngine(id) && finite(hp) && hp > 0) out.engineBest[id] = Math.min(hp, 20000);
  }
  // Results stored on builds also count.
  for (const id of order) {
    const build = out.builds[id];
    if (build.bestResult) {
      out.engineBest[build.engineId] = Math.max(out.engineBest[build.engineId] ?? 0, build.bestResult.peakHp);
    }
  }
  if (Array.isArray(raw.dynoHistory)) {
    for (const entry of raw.dynoHistory.slice(0, Progression.DYNO_HISTORY)) {
      if (isPlainObject(entry) && getEngine(entry.engineId) && finite(entry.hp) && finite(entry.time)) {
        out.dynoHistory.push({
          engineId: entry.engineId as string,
          hp: clamp(entry.hp, 0, 20000),
          time: clamp(entry.time, 0, 1e11),
        });
      }
    }
  }
  if (isPlainObject(raw.leaderboards)) {
    const boards = raw.leaderboards;
    for (const board of BOARDS) {
      const list = boards[board];
      if (!Array.isArray(list)) continue;
      const clean: BoardEntry[] = [];
      for (const item of list.slice(0, BOARD_SIZE)) {
        const entry = sanitizeBoardEntry(item);
        if (entry) clean.push(entry);
      }
      clean.sort((a, b) => b.hp - a.hp);
      out.leaderboards[board] = clean;
    }
  }
  out.playtimeAccum = num(raw.playtimeAccum, 0, 0, Progression.PLAYTIME_INTERVAL);
  out.lastOnline = num(raw.lastOnline, now, 0, 1e11);
  out.created = num(raw.created, now, 0, 1e11);
  if (isPlainObject(raw.settings)) {
    const s = raw.settings;
    out.settings.fastInstall = s.fastInstall === true;
    out.settings.units = s.units === "Imperial" ? "Imperial" : "Metric";
    out.settings.showHints = s.showHints !== false;
    out.settings.reducedMotion = s.reducedMotion === true;
    out.settings.graphics = s.graphics === "Low" ? "Low" : "High";
    // On unless switched off: saves from before the setting existed get unlimited money too.
    out.settings.sandbox = s.sandbox !== false;
    if (isPlainObject(s.volumes)) {
      const volumes = s.volumes;
      for (const key of VOLUME_KEYS) out.settings.volumes[key] = num(volumes[key], out.settings.volumes[key], 0, 1);
    }
  }
  if (isPlainObject(raw.workshop)) {
    const w = raw.workshop;
    // Only known options survive; ownership keys are "key:id".
    for (const key of Progression.WORKSHOP_KEYS) {
      const value = w[key];
      if (typeof value === "string" && Progression.workshopOption(key, value)) out.workshop[key] = value;
    }
    for (const [ownedKey, value] of entries(w.owned)) {
      const m = WORKSHOP_OWNED.exec(ownedKey);
      if (value === true && m && Progression.workshopOption(m[1], m[2])) out.workshop.owned[ownedKey] = true;
    }
    // An equipped paid option is owned.
    for (const key of Progression.WORKSHOP_KEYS) {
      const option = Progression.workshopOption(key, out.workshop[key]);
      if (option && option.price > 0) out.workshop.owned[key + ":" + option.id] = true;
    }
  }
  // Everyone owns the free starter engine.
  if (!out.ownedEngines[Progression.STARTER_ENGINE]) {
    out.ownedEngines[Progression.STARTER_ENGINE] = true;
    out.stats.enginesOwned += 1;
  }
  return out;
}

/** True when this profile can use a part on an engine: free parts always, the rest once bought. */
export function ownsPart(profile: Profile, partId: string, engineId: string): boolean {
  const part = getPart(partId);
  const engine = getEngine(engineId);
  if (!part || !engine) return false;
  if (priceFor(part, engine) <= 0) return true;
  return profile.ownedParts[ownershipKey(part, engineId)] === true;
}

/** Engine list index used by share codes (stable order of the data file). */
export function engineIndex(engineId: string): number {
  return ENGINES.findIndex((e) => e.id === engineId);
}
