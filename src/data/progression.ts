// Progression rules: money, install times, rewards, achievements, daily
// challenges, paint and the workshop look. Tables come from the original
// data (generated/progression.json, exported from the original Luau version
// and now maintained here); the functions are ported verbatim.

import raw from "./generated/progression.json";
import { clamp } from "../util/math";
import { Rng } from "../util/rng";
import type { EngineDef } from "./engines";
import { PART_BY_ID, priceFor } from "./parts";

export interface Achievement {
  id: string;
  name: string;
  description: string;
  reward: number;
  stat: string;
  target: number;
}

export interface Challenge {
  id: string;
  text: string;
  kind: "counter" | "dyno";
  event?: string;
  stat?: string;
  filter?: string;
  target: number;
  reward: number;
}

export interface PaintColor {
  id: string;
  name: string;
  rgb: [number, number, number];
}

export interface WorkshopOption {
  id: string;
  name: string;
  price: number;
  material: string;
  rgb: [number, number, number];
  reflectance?: number;
  brightness?: number;
}

export type WorkshopKey = "floor" | "walls" | "lighting";

interface RawProgression {
  START_MONEY: number;
  MAX_MONEY: number;
  MAX_BUILDS: number;
  MAX_RESULTS_PER_BUILD: number;
  STARTER_ENGINE: string;
  TUNE_SLOTS: number;
  DEFAULT_TUNE_NAMES: string[];
  INSTALL_TIME: Record<string, number>;
  FAST_INSTALL_FACTOR: number;
  REMOVE_FACTOR: number;
  DAILY_REWARDS: number[];
  PLAYTIME_INTERVAL: number;
  PLAYTIME_REWARD: number;
  OFFLINE_CAP_SECONDS: number;
  OFFLINE_MIN_SECONDS: number;
  DYNO_COOLDOWN: number;
  DYNO_HISTORY: number;
  DYNO_REPEAT_WINDOW: number;
  HP_MILESTONES: number[];
  REPAIR_LABOUR: number;
  REPAIR_PART_FRACTION: number;
  REPAIR_BASE_PART: number;
  ACHIEVEMENTS: Achievement[];
  CHALLENGE_POOL: Challenge[];
  PAINT_ZONES: string[];
  PAINT_COLORS: PaintColor[];
  PAINT_FINISHES: string[];
  PAINT_PRICE: number;
  WORKSHOP_KEYS: WorkshopKey[];
  WORKSHOP_LABELS: Record<WorkshopKey, string>;
  WORKSHOP: Record<WorkshopKey, WorkshopOption[]>;
}

const P = raw as unknown as RawProgression;

export const START_MONEY = P.START_MONEY;
export const MAX_MONEY = P.MAX_MONEY;
export const MAX_BUILDS = P.MAX_BUILDS;
export const MAX_RESULTS_PER_BUILD = P.MAX_RESULTS_PER_BUILD;
export const STARTER_ENGINE = P.STARTER_ENGINE;
export const TUNE_SLOTS = P.TUNE_SLOTS;
export const DEFAULT_TUNE_NAMES = P.DEFAULT_TUNE_NAMES;
export const INSTALL_TIME = P.INSTALL_TIME;
export const FAST_INSTALL_FACTOR = P.FAST_INSTALL_FACTOR;
export const REMOVE_FACTOR = P.REMOVE_FACTOR;
export const DAILY_REWARDS = P.DAILY_REWARDS;
export const PLAYTIME_INTERVAL = P.PLAYTIME_INTERVAL;
export const PLAYTIME_REWARD = P.PLAYTIME_REWARD;
export const OFFLINE_CAP_SECONDS = P.OFFLINE_CAP_SECONDS;
export const OFFLINE_MIN_SECONDS = P.OFFLINE_MIN_SECONDS;
export const DYNO_COOLDOWN = P.DYNO_COOLDOWN;
export const DYNO_HISTORY = P.DYNO_HISTORY;
export const DYNO_REPEAT_WINDOW = P.DYNO_REPEAT_WINDOW;
export const HP_MILESTONES = P.HP_MILESTONES;
export const REPAIR_LABOUR = P.REPAIR_LABOUR;
export const REPAIR_PART_FRACTION = P.REPAIR_PART_FRACTION;
export const REPAIR_BASE_PART = P.REPAIR_BASE_PART;
export const ACHIEVEMENTS = P.ACHIEVEMENTS;
export const CHALLENGE_POOL = P.CHALLENGE_POOL;
export const PAINT_ZONES = P.PAINT_ZONES;
export const PAINT_COLORS = P.PAINT_COLORS;
export const PAINT_FINISHES = P.PAINT_FINISHES;
export const PAINT_PRICE = P.PAINT_PRICE;
export const WORKSHOP_KEYS = P.WORKSHOP_KEYS;
export const WORKSHOP_LABELS = P.WORKSHOP_LABELS;
export const WORKSHOP = P.WORKSHOP;

export const ACHIEVEMENT_BY_ID: Record<string, Achievement> = Object.fromEntries(ACHIEVEMENTS.map((a) => [a.id, a]));
export const CHALLENGE_BY_ID: Record<string, Challenge> = Object.fromEntries(CHALLENGE_POOL.map((c) => [c.id, c]));
export const PAINT_BY_ID: Record<string, PaintColor> = Object.fromEntries(PAINT_COLORS.map((c) => [c.id, c]));

/** Installation time (seconds) for a slot. */
export function installTime(slotKey: string, fast: boolean, removing = false): number {
  let base = INSTALL_TIME[slotKey] ?? 2;
  if (removing) base *= REMOVE_FACTOR;
  if (fast) base *= FAST_INSTALL_FACTOR;
  return base;
}

/** Daily login streak rewards (day 7 repeats). */
export function dailyReward(streak: number): number {
  const index = clamp(streak, 1, DAILY_REWARDS.length);
  return DAILY_REWARDS[index - 1];
}

/** UTC day number used for daily resets. */
export function dayNumber(unixTime: number): number {
  return Math.floor(unixTime / 86400);
}

export interface DailyStatus {
  canClaim: boolean;
  nextStreak: number;
  reward: number;
  secondsUntilReset: number;
}

/** Daily reward state at `now` (unix seconds). */
export function dailyStatus(profile: { daily: { lastClaimDay: number; streak: number } }, now: number): DailyStatus {
  const today = dayNumber(now);
  const last = profile.daily.lastClaimDay;
  const canClaim = last !== today;
  const streak = last === today - 1 ? profile.daily.streak + 1 : last === today ? profile.daily.streak : 1;
  return { canClaim, nextStreak: streak, reward: dailyReward(streak), secondsUntilReset: (today + 1) * 86400 - now };
}

/** Whether a profile may buy an engine: [unlocked, reason]. */
export function engineUnlocked(
  profile: { stats?: { bestHp?: number; buildsCompleted?: number }; settings?: { sandbox?: boolean } },
  engine: EngineDef,
): [boolean, string | undefined] {
  const unlock = engine.unlock;
  if (!unlock || profile.settings?.sandbox === true) return [true, undefined];
  const stats = profile.stats ?? {};
  if (unlock.minBestHp !== undefined && (stats.bestHp ?? 0) < unlock.minBestHp) return [false, unlock.text];
  if (unlock.minBuildsCompleted !== undefined && (stats.buildsCompleted ?? 0) < unlock.minBuildsCompleted)
    return [false, unlock.text];
  return [true, undefined];
}

export function offlineRatePerHour(bestHp: number): number {
  return Math.floor(clamp(60 + bestHp * 0.8, 60, 900));
}

/** Offline earnings: the workshop keeps renting dyno time while you are away (capped). */
export function offlineEarnings(bestHp: number, secondsAway: number): number {
  if (secondsAway < OFFLINE_MIN_SECONDS) return 0;
  const seconds = Math.min(secondsAway, OFFLINE_CAP_SECONDS);
  return Math.floor((offlineRatePerHour(bestHp) * seconds) / 3600);
}

/** Dyno run payout. Repeating an identical result pays less; beating your best pays a bonus. */
export function dynoReward(hp: number, improvement: number, repeats: number): number {
  const base = 120 + 2.2 * Math.max(hp, 0) ** 0.9;
  const repeatFactor = repeats <= 0 ? 1 : Math.max(0.25, 1 - 0.25 * repeats);
  const bonus = Math.max(0, improvement) * 15;
  return Math.floor(base * repeatFactor + bonus);
}

export function milestoneReward(hp: number): number {
  return hp * 6;
}

function roundMoney(x: number): number {
  return Math.floor(x / 10 + 0.5) * 10;
}

/** Total repair cost and a per-component breakdown. A destroyed component is replaced at full part price. */
export function repairCost(
  engine: EngineDef,
  installed: Record<string, string>,
  health: Record<string, number>,
): [number, Record<string, number>] {
  let total = 0;
  const breakdown: Record<string, number> = {};
  for (const [key, value] of Object.entries(health)) {
    if (value < 100) {
      const partId = installed[key];
      const part = partId ? PART_BY_ID[partId] : undefined;
      const partValue = Math.max(REPAIR_BASE_PART * (engine.partPriceMultiplier ?? 1), part ? priceFor(part, engine) : 0);
      const damage = (100 - value) / 100;
      const cost = value <= 0 ? partValue + REPAIR_LABOUR : REPAIR_LABOUR + partValue * REPAIR_PART_FRACTION * damage;
      breakdown[key] = roundMoney(cost);
      total += breakdown[key];
    }
  }
  return [total, breakdown];
}

/** Rebuild (resets wear): labour plus a share of the build's value. */
export function rebuildCost(engine: EngineDef, installed: Record<string, string>, wear: number): number {
  if (wear < 1) return 0;
  let value = 0;
  for (const partId of Object.values(installed)) {
    const part = PART_BY_ID[partId];
    if (part) value += priceFor(part, engine);
  }
  return roundMoney(((300 + 0.02 * (engine.price ?? 0) + 0.05 * value) * wear) / 100 + 200);
}

/** Three challenges per UTC day, chosen deterministically. */
export function dailyChallenges(day: number): Challenge[] {
  const rng = new Rng(day * 7919 + 17);
  const pool = CHALLENGE_POOL.slice();
  rng.shuffle(pool);
  const picked: Challenge[] = [];
  const usedEvents = new Set<string>();
  for (const challenge of pool) {
    const key = challenge.event ?? (challenge.stat ?? "") + (challenge.filter ?? "");
    if (!usedEvents.has(key)) {
      usedEvents.add(key);
      picked.push(challenge);
      if (picked.length === 3) break;
    }
  }
  return picked;
}

export function paintColor(id: string): [number, number, number] {
  const entry = PAINT_BY_ID[id] ?? PAINT_BY_ID.Natural;
  return entry.rgb;
}

export const WORKSHOP_BY_ID: Record<string, Record<string, WorkshopOption>> = Object.fromEntries(
  Object.entries(WORKSHOP).map(([key, options]) => [key, Object.fromEntries(options.map((o) => [o.id, o]))]),
);

/** The option for key/id, or undefined when either is unknown. */
export function workshopOption(key: unknown, id: unknown): WorkshopOption | undefined {
  if (typeof key !== "string" || typeof id !== "string") return undefined;
  const byId = Object.prototype.hasOwnProperty.call(WORKSHOP_BY_ID, key) ? WORKSHOP_BY_ID[key] : undefined;
  if (!byId || !Object.prototype.hasOwnProperty.call(byId, id)) return undefined;
  return byId[id];
}

export interface WorkshopLook {
  floor: string;
  walls: string;
  lighting: string;
  owned: Record<string, boolean>;
}

/** The default (free) look. */
export function defaultWorkshop(): WorkshopLook {
  return { floor: WORKSHOP.floor[0].id, walls: WORKSHOP.walls[0].id, lighting: WORKSHOP.lighting[0].id, owned: {} };
}

/** Price to switch to an option (free options and options bought before cost nothing). */
export function workshopPrice(workshop: WorkshopLook | undefined, key: string, id: string): number {
  const option = workshopOption(key, id);
  if (!option || option.price <= 0) return 0;
  if (workshop && workshop.owned && workshop.owned[key + ":" + id]) return 0;
  return option.price;
}
