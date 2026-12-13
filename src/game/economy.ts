// Money, purchases and rewards. Every function works on a request context:
//   ctx.profile  the profile (changed in place)
//   ctx.now      unix time of the request, in seconds
//   ctx.notes    messages to show the player
//   ctx.dirty    profile sections that changed
// Prices always come from the part catalogue, never from the caller.

import { getEngine } from "../data/engines";
import { getPart, ownershipKey, priceFor } from "../data/parts";
import * as Progression from "../data/progression";
import type { Challenge } from "../data/progression";
import { fitsEngine } from "../sim/compatibility";
import { money } from "../util/format";
import { ownsPart, type Profile, type StatKey } from "./profile";

export type NoteKind =
  | "Money"
  | "Purchase"
  | "Challenge"
  | "Achievement"
  | "Build"
  | "Repair"
  | "Failure"
  | "Error"
  | "Warning"
  | "Info";

export interface Note {
  kind: NoteKind;
  text: string;
}

export type Dirty = Partial<Record<string, boolean>> & { builds?: Record<string, boolean> };

export interface Ctx {
  profile: Profile;
  now: number;
  notes: Note[];
  dirty: Dirty;
}

export type Outcome<T = undefined> = [true, T] | [false, string];

export function newCtx(profile: Profile, now: number): Ctx {
  return { profile, now, notes: [], dirty: {} };
}

export function note(ctx: Ctx, kind: NoteKind, text: string): void {
  ctx.notes.push({ kind, text });
}

/** Adds money (rewards). Counts toward "earn" challenges and stats. */
export function grant(ctx: Ctx, amount: number, reason?: string): void {
  if (amount <= 0) return;
  const profile = ctx.profile;
  amount = Math.floor(amount);
  profile.money = Math.min(profile.money + amount, Progression.MAX_MONEY);
  profile.stats.moneyEarned += amount;
  ctx.dirty.money = true;
  ctx.dirty.stats = true;
  if (reason) note(ctx, "Money", `+${money(amount)}  ${reason}`);
  progress(ctx, "earn", amount);
}

/** Removes money for a purchase (nothing in the sandbox: money is unlimited). */
export function charge(ctx: Ctx, amount: number): Outcome {
  const profile = ctx.profile;
  amount = Math.floor(amount);
  if (amount <= 0 || profile.settings?.sandbox === true) return [true, undefined];
  if (profile.money < amount) {
    return [false, `Not enough money: this costs ${money(amount)} and you have ${money(profile.money)}.`];
  }
  profile.money -= amount;
  ctx.dirty.money = true;
  return [true, undefined];
}

// ---------------------------------------------------------------------------
// Purchases
// ---------------------------------------------------------------------------

/** Buys an engine with its factory parts. */
export function buyEngine(ctx: Ctx, engineId: unknown): Outcome {
  const engine = getEngine(engineId);
  if (!engine) return [false, "Unknown engine."];
  const profile = ctx.profile;
  if (profile.ownedEngines[engine.id]) return [false, "You already own this engine."];
  const [unlocked, why] = Progression.engineUnlocked(profile, engine);
  if (!unlocked) return [false, why ?? "Locked."];
  const charged = charge(ctx, engine.price);
  if (!charged[0]) return charged;
  profile.ownedEngines[engine.id] = true;
  // The engine arrives with its factory components.
  for (const partId of Object.values(engine.stock)) {
    const part = getPart(partId);
    if (part) profile.ownedParts[ownershipKey(part, engine.id)] = true;
  }
  profile.stats.enginesOwned += 1;
  ctx.dirty.ownedEngines = true;
  ctx.dirty.ownedParts = true;
  ctx.dirty.stats = true;
  note(ctx, "Purchase", "Bought the " + engine.name + ".");
  checkAchievements(ctx);
  return [true, undefined];
}

/** Buys a part for an engine. */
export function buyPart(ctx: Ctx, partId: unknown, engineId: unknown): Outcome {
  const part = getPart(partId);
  const engine = getEngine(engineId);
  if (!part || !engine) return [false, "Unknown part or engine."];
  const profile = ctx.profile;
  if (!profile.ownedEngines[engine.id]) return [false, "You do not own this engine."];
  const fits = fitsEngine(part, engine);
  if (!fits[0]) return fits;
  if (ownsPart(profile, part.id, engine.id)) return [false, "You already own this part."];
  const price = priceFor(part, engine);
  const charged = charge(ctx, price);
  if (!charged[0]) return charged;
  profile.ownedParts[ownershipKey(part, engine.id)] = true;
  ctx.dirty.ownedParts = true;
  note(ctx, "Purchase", `Bought ${part.name} for ${money(price)}.`);
  return [true, undefined];
}

/** Changes one part of the bay's look. Paid options are bought once. */
export function setWorkshop(ctx: Ctx, key: unknown, id: unknown): Outcome {
  const option = Progression.workshopOption(key, id);
  if (!option || typeof key !== "string" || typeof id !== "string") return [false, "Unknown bay option."];
  const workshop = ctx.profile.workshop;
  const k = key as Progression.WorkshopKey;
  if (workshop[k] === id) return [true, undefined];
  const price = Progression.workshopPrice(workshop, key, id);
  if (price > 0) {
    const charged = charge(ctx, price);
    if (!charged[0]) return charged;
    workshop.owned[key + ":" + id] = true;
    note(ctx, "Purchase", `Bought ${option.name} for your bay (${money(price)}).`);
  }
  workshop[k] = id;
  ctx.dirty.workshop = true;
  return [true, undefined];
}

// ---------------------------------------------------------------------------
// Daily reward, playtime, offline earnings
// ---------------------------------------------------------------------------

export function claimDaily(ctx: Ctx): Outcome {
  const profile = ctx.profile;
  const status = Progression.dailyStatus(profile, ctx.now);
  if (!status.canClaim) {
    const hours = Math.ceil(status.secondsUntilReset / 3600);
    return [false, `Already claimed today. Come back in about ${hours} h.`];
  }
  profile.daily.lastClaimDay = Progression.dayNumber(ctx.now);
  profile.daily.streak = status.nextStreak;
  ctx.dirty.daily = true;
  grant(ctx, status.reward, `Daily reward (day ${status.nextStreak} streak)`);
  return [true, undefined];
}

/** Advances playtime by dt seconds and pays the playtime reward. */
export function tickPlaytime(ctx: Ctx, dt: number): void {
  const profile = ctx.profile;
  profile.stats.playtime += dt;
  profile.playtimeAccum += dt;
  ctx.dirty.stats = true;
  if (profile.playtimeAccum >= Progression.PLAYTIME_INTERVAL) {
    profile.playtimeAccum -= Progression.PLAYTIME_INTERVAL;
    grant(ctx, Progression.PLAYTIME_REWARD, "Playtime bonus");
  }
  checkAchievements(ctx);
}

/** Pays capped offline earnings once per session (on load). */
export function payOffline(ctx: Ctx): void {
  const profile = ctx.profile;
  const away = ctx.now - profile.lastOnline;
  const amount = Progression.offlineEarnings(profile.stats.bestHp, away);
  if (amount > 0) {
    const hours = Math.min(away, Progression.OFFLINE_CAP_SECONDS) / 3600;
    grant(ctx, amount, `Workshop dyno rental while away (${hours.toFixed(1)} h)`);
  }
  profile.lastOnline = ctx.now;
}

// ---------------------------------------------------------------------------
// Challenges and achievements
// ---------------------------------------------------------------------------

export function refreshChallenges(ctx: Ctx): void {
  const profile = ctx.profile;
  const today = Progression.dayNumber(ctx.now);
  if (profile.challenges.day !== today) {
    profile.challenges = { day: today, progress: {}, completed: {}, claimed: {} };
    ctx.dirty.challenges = true;
  }
}

function completeChallenge(ctx: Ctx, challenge: Challenge): void {
  const c = ctx.profile.challenges;
  if (!c.completed[challenge.id]) {
    c.completed[challenge.id] = true;
    ctx.dirty.challenges = true;
    note(ctx, "Challenge", "Challenge complete: " + challenge.text + ". Claim your reward!");
  }
}

/** Counter challenge progress ("dynoRun", "install", "tune", "start", "earn"). */
export function progress(ctx: Ctx, event: string, amount: number): void {
  refreshChallenges(ctx);
  const c = ctx.profile.challenges;
  for (const challenge of Progression.dailyChallenges(c.day)) {
    if (challenge.kind === "counter" && challenge.event === event && !c.completed[challenge.id]) {
      c.progress[challenge.id] = (c.progress[challenge.id] ?? 0) + amount;
      ctx.dirty.challenges = true;
      if (c.progress[challenge.id] >= challenge.target) completeChallenge(ctx, challenge);
    }
  }
}

export interface DynoFacts {
  peakHp: number;
  peakTorque: number;
  maxBoost: number;
  maxRpm: number;
  naturallyAspirated: boolean;
  diesel: boolean;
  stockBlock: boolean;
}

/** Dyno challenges, evaluated against a result from the game's own dyno. */
export function dynoChallenges(ctx: Ctx, result: DynoFacts): void {
  refreshChallenges(ctx);
  const c = ctx.profile.challenges;
  for (const challenge of Progression.dailyChallenges(c.day)) {
    if (challenge.kind !== "dyno" || c.completed[challenge.id]) continue;
    const filter = challenge.filter;
    const eligible =
      filter === undefined ||
      (filter === "NA" && result.naturallyAspirated) ||
      (filter === "Diesel" && result.diesel) ||
      (filter === "Stock" && result.stockBlock);
    if (!eligible) continue;
    let value = 0;
    if (challenge.stat === "hp") value = result.peakHp;
    else if (challenge.stat === "torque") value = result.peakTorque;
    else if (challenge.stat === "boost") value = result.maxBoost;
    else if (challenge.stat === "rpm") value = result.maxRpm;
    c.progress[challenge.id] = Math.max(c.progress[challenge.id] ?? 0, value);
    ctx.dirty.challenges = true;
    if (value >= challenge.target) completeChallenge(ctx, challenge);
  }
}

export function claimChallenge(ctx: Ctx, id: unknown): Outcome {
  refreshChallenges(ctx);
  const c = ctx.profile.challenges;
  if (typeof id !== "string" || !Object.prototype.hasOwnProperty.call(Progression.CHALLENGE_BY_ID, id)) {
    return [false, "Unknown challenge."];
  }
  const challenge = Progression.CHALLENGE_BY_ID[id];
  if (!Progression.dailyChallenges(c.day).some((t) => t.id === id)) return [false, "That challenge is not active today."];
  if (!c.completed[id]) return [false, "Complete the challenge first."];
  if (c.claimed[id]) return [false, "Reward already claimed."];
  c.claimed[id] = true;
  ctx.dirty.challenges = true;
  grant(ctx, challenge.reward, "Challenge: " + challenge.text);
  return [true, undefined];
}

/** Updates a statistic ("add" or "max") and checks achievements. */
export function stat(ctx: Ctx, key: StatKey, value: number, mode: "add" | "max" = "add"): void {
  const stats = ctx.profile.stats;
  stats[key] = mode === "max" ? Math.max(stats[key] ?? 0, value) : (stats[key] ?? 0) + value;
  ctx.dirty.stats = true;
  checkAchievements(ctx);
}

export function checkAchievements(ctx: Ctx): void {
  const profile = ctx.profile;
  for (const achievement of Progression.ACHIEVEMENTS) {
    const value = (profile.stats as Record<string, number>)[achievement.stat] ?? 0;
    if (!profile.achievements[achievement.id] && value >= achievement.target) {
      profile.achievements[achievement.id] = true;
      ctx.dirty.achievements = true;
      note(ctx, "Achievement", "Achievement unlocked: " + achievement.name);
      grant(ctx, achievement.reward, achievement.name);
    }
  }
}

// ---------------------------------------------------------------------------
// Dyno payout
// ---------------------------------------------------------------------------

/**
 * Pays a valid dyno result and updates records. The improvement bonus is
 * measured against the best result ever recorded for this engine type, and
 * repeats are counted across all recent runs, so new or duplicated builds
 * cannot re-earn old bonuses. `buildBestHp` is the build's best before this run.
 */
export function dynoPayout(ctx: Ctx, engineId: string, buildBestHp: number, result: DynoFacts): number {
  const profile = ctx.profile;
  const stats = profile.stats;
  const previousEngineBest = Math.max(buildBestHp, profile.engineBest[engineId] ?? 0);
  const improvement = Math.max(0, result.peakHp - previousEngineBest);
  const tolerance = Math.max(1, result.peakHp * 0.01);
  let repeats = 0;
  for (const old of profile.dynoHistory) {
    if (
      old.engineId === engineId &&
      ctx.now - old.time <= Progression.DYNO_REPEAT_WINDOW &&
      Math.abs(old.hp - result.peakHp) <= tolerance
    ) {
      repeats += 1;
    }
  }
  profile.dynoHistory.unshift({ engineId, hp: result.peakHp, time: ctx.now });
  profile.dynoHistory.length = Math.min(profile.dynoHistory.length, Progression.DYNO_HISTORY);
  profile.engineBest[engineId] = Math.max(previousEngineBest, result.peakHp);
  ctx.dirty.engineBest = true;
  const reward = Progression.dynoReward(result.peakHp, improvement, repeats);
  const previousBest = stats.bestHp;
  grant(ctx, reward, `Dyno run: ${result.peakHp.toFixed(1)} hp`);
  // Milestones crossed for the first time.
  for (const milestone of Progression.HP_MILESTONES) {
    if (previousBest < milestone && result.peakHp >= milestone) {
      grant(ctx, Progression.milestoneReward(milestone), `${milestone} hp milestone!`);
    }
  }
  stat(ctx, "dynoRuns", 1);
  stat(ctx, "bestHp", result.peakHp, "max");
  if (result.naturallyAspirated) stat(ctx, "bestHpNA", result.peakHp, "max");
  if (result.stockBlock) stat(ctx, "bestHpStock", result.peakHp, "max");
  if (result.diesel) stat(ctx, "bestTorqueDiesel", result.peakTorque, "max");
  stat(ctx, "maxBoost", result.maxBoost, "max");
  stat(ctx, "maxDynoRpm", result.maxRpm, "max");
  progress(ctx, "dynoRun", 1);
  dynoChallenges(ctx, result);
  return reward;
}
