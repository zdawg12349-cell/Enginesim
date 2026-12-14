// Game logic: profile sanitising, purchases, timed installs, the engine
// runner, dyno payouts, leaderboards, saves and share codes.

import { describe, expect, it } from "vitest";
import { ENGINES, ENGINE_BY_ID } from "../src/data/engines";
import { PARTS, ownershipKey, priceFor } from "../src/data/parts";
import * as Progression from "../src/data/progression";
import { canStart, fitsEngine } from "../src/sim/compatibility";
import { Game, MemoryStore, isEngineActive, type DynoMessage } from "../src/game/game";
import * as Profile from "../src/game/profile";
import * as Share from "../src/game/share";
import { money } from "../src/util/format";

const T0 = 1_800_000_000;

/** A new game. Most tests play the normal career economy, so unlimited money
 *  (on by default) is switched off unless `sandbox` is set. */
function newGame(
  store = new MemoryStore(),
  now = T0,
  sandbox = false,
): { game: Game; store: MemoryStore; clock: { t: number } } {
  const clock = { t: now };
  const game = new Game({ store, clock: () => clock.t });
  if (!sandbox) expect(game.request("SetSettings", { sandbox: false }).ok).toBe(true);
  return { game, store, clock };
}

/** Advances the game in 1/30 s frames (wall clock follows game time). */
function advance(game: Game, clock: { t: number }, seconds: number, until?: () => boolean): void {
  const dt = 1 / 30;
  for (let t = 0; t < seconds; t += dt) {
    game.tick(dt);
    clock.t += dt;
    if (until && until()) return;
  }
}

function assemble(game: Game, clock: { t: number }): void {
  const r = game.request("AssembleStock");
  expect(r.ok, r.reason).toBe(true);
  advance(game, clock, 2000, () => !game.hasWork());
  expect(game.hasWork()).toBe(false);
}

describe("new game", () => {
  it("starts with the starter engine on the stand and saves", () => {
    const { game, store } = newGame();
    const p = game.profile;
    expect(p.money).toBe(Progression.START_MONEY);
    expect(p.ownedEngines[Progression.STARTER_ENGINE]).toBe(true);
    expect(p.buildOrder.length).toBe(1);
    const build = game.activeBuild();
    expect(build?.engineId).toBe(Progression.STARTER_ENGINE);
    expect(build?.installed).toEqual({ Block: ENGINE_BY_ID[Progression.STARTER_ENGINE].stock.Block });
    expect(store.getItem(game.saveKey)).not.toBeNull();
    expect(game.session?.sim.spec.canStart).toBe(false);
  });

  it("rejects unknown actions and malformed payloads", () => {
    const { game } = newGame();
    expect(game.request("GiveMoney", { amount: 1e9 })).toEqual({ ok: false, reason: "Unknown request." });
    expect(game.request("__proto__")).toEqual({ ok: false, reason: "Unknown request." });
    expect(game.request("BuyEngine", [1, 2] as unknown)).toEqual({ ok: false, reason: "Invalid request data." });
    expect(game.request("BuyEngine", { engineId: "nope" }).ok).toBe(false);
    expect(game.profile.money).toBe(Progression.START_MONEY);
  });
});

describe("timed installs", () => {
  it("installs parts one by one over their install time", () => {
    const { game, clock } = newGame();
    const engine = ENGINE_BY_ID[Progression.STARTER_ENGINE];
    expect(game.request("AssembleStock").ok).toBe(true);
    const jobs = game.jobs();
    expect(jobs.current).toBeDefined();
    const first = jobs.current!;
    // Nothing is applied before the job's time is up.
    advance(game, clock, first.duration * 0.5);
    expect(game.activeBuild()!.installed[first.slot]).toBeUndefined();
    advance(game, clock, first.duration * 0.6);
    expect(game.activeBuild()!.installed[first.slot]).toBe(first.partId);
    advance(game, clock, 2000, () => !game.hasWork());
    const build = game.activeBuild()!;
    expect(canStart(engine, build.installed)[0]).toBe(true);
    expect(build.completedOnce).toBe(true);
    expect(game.profile.stats.buildsCompleted).toBe(1);
    expect(game.profile.stats.partsInstalled).toBe(Object.keys(build.installed).length - 1);
  });

  it("fast install shortens every job", () => {
    const slow = newGame().game;
    slow.request("AssembleStock");
    const fast = newGame().game;
    expect(fast.request("SetSettings", { fastInstall: true }).ok).toBe(true);
    fast.request("AssembleStock");
    expect(fast.jobs().current!.duration).toBeLessThan(slow.jobs().current!.duration);
  });

  it("will not work on a running engine, and cancels cleanly", () => {
    const { game, clock } = newGame();
    assemble(game, clock);
    expect(game.request("StartEngine").ok).toBe(true);
    advance(game, clock, 3);
    expect(isEngineActive(game.session!.sim)).toBe(true);
    const r = game.request("Remove", { slot: "Muffler" });
    expect(r.ok).toBe(false);
    expect(r.reason).toMatch(/Stop the engine/);
    game.request("StopEngine");
    advance(game, clock, 10, () => !isEngineActive(game.session!.sim));
    expect(game.request("Teardown").ok).toBe(true);
    expect(game.request("CancelJobs").ok).toBe(true);
    expect(game.hasWork()).toBe(false);
    expect(game.request("CancelJobs").ok).toBe(false);
  });

  it("buys parts with autoBuy at the catalogue price and refuses when short of money", () => {
    const { game, clock } = newGame();
    assemble(game, clock);
    const engine = ENGINE_BY_ID[Progression.STARTER_ENGINE];
    const build = game.activeBuild()!;
    const option = PARTS.find(
      (p) => p.slot === "Muffler" && p.id !== build.installed.Muffler && priceFor(p, engine) > 0 && fitsEngine(p, engine)[0],
    );
    expect(option).toBeDefined();
    const price = priceFor(option!, engine);
    const before = game.profile.money;
    const r = game.request("Install", { slot: "Muffler", partId: option!.id, autoBuy: true });
    expect(r.ok, r.reason).toBe(true);
    expect(game.profile.money).toBe(before - price);
    expect(game.profile.ownedParts[ownershipKey(option!, engine.id)]).toBe(true);
    advance(game, clock, 200, () => !game.hasWork());
    expect(game.activeBuild()!.installed.Muffler).toBe(option!.id);

    game.profile.money = 0;
    const expensive = PARTS.find(
      (p) => priceFor(p, engine) > 0 && fitsEngine(p, engine)[0] && !Profile.ownsPart(game.profile, p.id, engine.id),
    );
    expect(expensive).toBeDefined();
    if (expensive) {
      const denied = game.request("BuyPart", { partId: expensive.id });
      expect(denied.ok).toBe(false);
      expect(denied.reason).toMatch(/Not enough money/);
    }
  });
});

describe("engine and dyno", () => {
  it("runs a full dyno sweep and pays from the game's own result", () => {
    const { game, clock } = newGame();
    assemble(game, clock);
    const messages: DynoMessage[] = [];
    game.on("dyno", (m) => messages.push(m));
    const money = game.profile.money;
    expect(game.request("RunDyno").ok).toBe(true);
    expect(game.request("Install", { slot: "Muffler", partId: "x" }).reason).toMatch(/dyno/);
    expect(game.request("TunePatch", { patch: { kind: "scalar", key: "revLimit", value: 6000 } }).reason).toMatch(/locked/);
    advance(game, clock, 240, () => messages.some((m) => m.kind === "result"));
    const result = messages.find((m) => m.kind === "result");
    expect(result && result.kind === "result" && result.valid).toBe(true);
    if (!result || result.kind !== "result" || !result.summary) throw new Error("no result");
    expect(result.summary.peakHp).toBeGreaterThan(50);
    expect(result.reward).toBeGreaterThan(0);
    expect(game.profile.money).toBeGreaterThanOrEqual(money + result.reward);
    expect(game.profile.stats.dynoRuns).toBe(1);
    expect(game.profile.stats.bestHp).toBeCloseTo(result.summary.peakHp, 6);
    expect(game.profile.leaderboards.Overall[0].hp).toBeCloseTo(result.summary.peakHp, 6);
    expect(result.newRecords).toContain("Overall");
    expect(game.activeBuild()!.bestResult?.peakHp).toBeCloseTo(result.summary.peakHp, 6);
    // The cooldown applies straight away.
    expect(game.dynoCooldown()).toBeGreaterThan(0);
    expect(game.request("RunDyno").reason).toMatch(/cooling down/);

    // A duplicated build cannot re-earn the improvement bonus.
    // The dyno leaves the engine idling; work on it needs it stopped.
    expect(game.request("DuplicateBuild", { buildId: game.profile.activeBuild }).reason).toMatch(/Stop the engine/);
    game.request("StopEngine");
    advance(game, clock, Progression.DYNO_COOLDOWN + 1);
    const dup = game.request("DuplicateBuild", { buildId: game.profile.activeBuild });
    expect(dup.ok, dup.reason).toBe(true);
    messages.length = 0;
    expect(game.request("RunDyno").ok).toBe(true);
    advance(game, clock, 240, () => messages.some((m) => m.kind === "result"));
    const second = messages.find((m) => m.kind === "result");
    if (!second || second.kind !== "result") throw new Error("no second result");
    expect(second.reward).toBeLessThan(result.reward);
    // One leaderboard entry per build name.
    expect(game.profile.leaderboards.Overall.length).toBe(2);
  }, 60000);

  it("throttle input is validated", () => {
    const { game, clock } = newGame();
    assemble(game, clock);
    game.request("StartEngine");
    game.setInput(Number.NaN, false);
    expect(game.session!.throttle).toBe(0);
    game.setInput(5, false);
    expect(game.session!.throttle).toBe(0);
    game.setInput(0.4, true);
    expect(game.session!.throttle).toBe(0.4);
    expect(game.session!.launch).toBe(true);
  });
});

describe("saves", () => {
  it("round-trips through storage and keeps a backup", () => {
    const { game, store, clock } = newGame();
    assemble(game, clock);
    game.request("RenameBuild", { buildId: game.profile.activeBuild, name: "Garage Hero" });
    expect(game.save()).toBe(true);
    const again = new Game({ store, clock: () => clock.t });
    expect(again.activeBuild()!.name).toBe("Garage Hero");
    expect(again.activeBuild()!.installed).toEqual(game.activeBuild()!.installed);
    expect(store.getItem(game.backupKey)).not.toBeNull();
  });

  it("falls back to the backup when the save is damaged", () => {
    const { game, store, clock } = newGame();
    game.request("RenameBuild", { buildId: game.profile.activeBuild, name: "Backup Me" });
    game.save();
    game.request("RenameBuild", { buildId: game.profile.activeBuild, name: "Latest" });
    game.save();
    store.setItem(game.saveKey, "{not json");
    const again = new Game({ store, clock: () => clock.t });
    expect(again.activeBuild()!.name).toBe("Backup Me");
    expect(again.loadNotes.some((n) => n.kind === "Warning")).toBe(true);
  });

  it("sanitises a tampered save", () => {
    const tampered = {
      version: 3,
      money: -5,
      ownedEngines: { nope: true, __proto__: { polluted: true }, [ENGINES[16].id]: "yes" },
      ownedParts: { "fake|*": true, "turbo_large|nope": true },
      builds: {
        b1: { engineId: "i4_na_20", installed: { Block: "made_up", Muffler: "turbo_large" }, tunes: [{ revLimit: 1e9 }], activeTune: 99 },
        evil: { engineId: "i4_na_20" },
      },
      buildOrder: ["b1", "evil", "b1"],
      stats: { bestHp: Number.POSITIVE_INFINITY, starts: "lots" },
      leaderboards: { Overall: [{ hp: 99999, engineId: "i4_na_20" }, { hp: 300, engineId: "i4_na_20", buildName: "<b>x</b>" }] },
      settings: { volumes: { master: 7 }, units: "Furlongs" },
    };
    const p = Profile.sanitize(JSON.parse(JSON.stringify(tampered)), T0);
    expect(p.money).toBe(0);
    expect(Object.keys(p.ownedEngines)).toEqual([Progression.STARTER_ENGINE]);
    expect(p.ownedParts).toEqual({});
    expect(p.buildOrder).toEqual(["b1"]);
    const b = p.builds.b1;
    expect(b.installed).toEqual({ Block: ENGINE_BY_ID.i4_na_20.stock.Block });
    expect(b.activeTune).toBe(Progression.TUNE_SLOTS - 1);
    expect(b.tunes[0].revLimit).toBeLessThanOrEqual(20000);
    expect(p.stats.bestHp).toBe(0);
    expect(p.stats.starts).toBe(0);
    expect(p.leaderboards.Overall.length).toBe(1);
    expect(p.leaderboards.Overall[0].buildName).toBe(ENGINE_BY_ID.i4_na_20.name);
    expect(p.settings.volumes.master).toBe(1);
    expect(p.settings.units).toBe("Metric");
    expect(({} as Record<string, unknown>).polluted).toBeUndefined();
  });

  it("imports an exported save and rejects other files", () => {
    const { game, clock } = newGame();
    assemble(game, clock);
    const text = game.exportSave();
    const other = newGame().game;
    expect(other.importSave("hello")[0]).toBe(false);
    expect(other.importSave(JSON.stringify({ a: 1 }))[0]).toBe(false);
    expect(other.importSave(text)[0]).toBe(true);
    expect(other.activeBuild()!.installed).toEqual(game.activeBuild()!.installed);
    expect(other.session!.sim.spec.canStart).toBe(true);
  });
});

describe("share codes", () => {
  it("round-trips a build and rejects damaged codes", () => {
    const { game, clock } = newGame();
    assemble(game, clock);
    const r = game.request("ShareCode");
    expect(r.ok).toBe(true);
    const code = r.data as string;
    expect(code.startsWith("EW1.")).toBe(true);
    const decoded = Share.decode(code, T0);
    expect(decoded[0]).toBe(true);
    if (!decoded[0]) return;
    expect(decoded[1].installed).toEqual(game.activeBuild()!.installed);
    expect(decoded[1].results).toEqual([]);

    const [prefix, body, sum] = code.split(".");
    const flipped = body.slice(0, 10) + (body[10] === "A" ? "B" : "A") + body.slice(11);
    expect(Share.decode(`${prefix}.${flipped}.${sum}`, T0)[0]).toBe(false);
    expect(Share.decode("hello", T0)[0]).toBe(false);
    expect(Share.decode("x".repeat(20000), T0)[0]).toBe(false);
  });

  it("loads a visitor build that runs without touching the profile", () => {
    const { game, clock } = newGame();
    assemble(game, clock);
    const code = game.request("ShareCode").data as string;
    const before = JSON.stringify(game.profile.builds);
    expect(game.request("LoadShareCode", { code }).ok).toBe(true);
    expect(game.focus).toBe("visitor");
    expect(game.request("Install", { slot: "Muffler", partId: "x" }).reason).toMatch(/visitor/);
    expect(game.request("StartEngine").ok).toBe(true);
    advance(game, clock, 4);
    expect(game.visitor!.session.sim.s.running).toBe(true);
    expect(isEngineActive(game.session!.sim)).toBe(false);
    expect(game.request("StopEngine").ok).toBe(true);
    expect(game.request("CopyVisitorTune").ok).toBe(true);
    expect(game.request("LeaveVisitor").ok).toBe(true);
    expect(game.focus).toBe("own");
    expect(game.profile.stats.starts).toBe(0);
    expect(JSON.parse(before).b1.installed).toEqual(game.profile.builds.b1.installed);
  });
});

describe("unlimited money (sandbox)", () => {
  it("is on for new players and for saves from before the setting existed", () => {
    const { game, store } = newGame(new MemoryStore(), T0, true);
    expect(game.profile.settings.sandbox).toBe(true);
    expect(Profile.defaultSettings().sandbox).toBe(true);
    const raw = JSON.parse(JSON.stringify(game.profile));
    delete raw.settings.sandbox;
    expect(Profile.sanitize(raw, T0).settings.sandbox).toBe(true);
    game.save();
    expect(new Game({ store, clock: () => T0 }).profile.settings.sandbox).toBe(true);
  });

  it("makes everything free and unlocks every engine, then gives the real balance back", () => {
    const { game, store, clock } = newGame();
    const locked = ENGINES.find((e) => e.unlock && !Progression.engineUnlocked(game.profile, e)[0]);
    expect(locked).toBeDefined();
    game.profile.money = 0;
    expect(game.request("BuyEngine", { engineId: locked!.id }).ok).toBe(false);

    const on = game.request("SetSettings", { sandbox: true });
    expect(on.ok, on.reason).toBe(true);
    expect(game.profile.settings.sandbox).toBe(true);
    const bought = game.request("BuyEngine", { engineId: locked!.id });
    expect(bought.ok, bought.reason).toBe(true);
    expect(game.activeBuild()!.engineId).toBe(locked!.id);
    expect(game.profile.money).toBe(0);

    // Parts (with autoBuy), paint and workshop upgrades cost nothing either.
    const engine = locked!;
    const part = PARTS.find((p) => p.slot === "Block" && fitsEngine(p, engine)[0] && priceFor(p, engine) > 0);
    expect(part).toBeDefined();
    const buyPart = game.request("BuyPart", { partId: part!.id });
    expect(buyPart.ok, buyPart.reason).toBe(true);
    expect(Profile.ownsPart(game.profile, part!.id, engine.id)).toBe(true);
    expect(game.request("AssembleStock").ok).toBe(true);
    advance(game, clock, 4000, () => !game.hasWork());
    expect(game.hasWork()).toBe(false);
    expect(game.profile.money).toBe(0);

    // The setting is saved, and switching it off restores the normal economy.
    game.save();
    const reloaded = new Game({ store, clock: () => clock.t });
    expect(reloaded.profile.settings.sandbox).toBe(true);
    expect(reloaded.request("SetSettings", { sandbox: false }).ok).toBe(true);
    reloaded.profile.money = 0;
    const costly = PARTS.find(
      (p) => priceFor(p, engine) > 0 && fitsEngine(p, engine)[0] && !Profile.ownsPart(reloaded.profile, p.id, engine.id),
    );
    expect(costly).toBeDefined();
    expect(reloaded.request("BuyPart", { partId: costly!.id }).reason).toMatch(/Not enough money/);
  });

  it("only accepts a true or false setting, and only an explicit false in a save switches it off", () => {
    const { game } = newGame();
    expect(game.request("SetSettings", { sandbox: "yes" }).ok).toBe(false);
    expect(game.profile.settings.sandbox).toBe(false);
    const raw = JSON.parse(JSON.stringify(game.profile));
    expect(Profile.sanitize(raw, T0).settings.sandbox).toBe(false);
    raw.settings.sandbox = 0;
    expect(Profile.sanitize(raw, T0).settings.sandbox).toBe(true);
    raw.settings.sandbox = true;
    expect(Profile.sanitize(raw, T0).settings.sandbox).toBe(true);
  });
});

describe("progression", () => {
  it("pays the daily reward once per day and offline earnings on load", () => {
    const { game, store, clock } = newGame();
    expect(game.request("ClaimDaily").ok).toBe(true);
    expect(game.request("ClaimDaily").ok).toBe(false);
    game.profile.stats.bestHp = 300;
    game.save();
    clock.t += 3 * 3600;
    const later = new Game({ store, clock: () => clock.t });
    const expected = Progression.offlineEarnings(300, 3 * 3600);
    expect(expected).toBeGreaterThan(0);
    const away = later.loadNotes.find((n) => n.text.includes("while away"));
    expect(away?.text).toContain(money(expected));
    // Achievements unlocked by the stats may pay on top.
    expect(later.profile.money).toBeGreaterThanOrEqual(game.profile.money + expected);
  });

  it("refuses to delete the last build and buys engines with a fresh build", () => {
    const { game } = newGame();
    expect(game.request("DeleteBuild", { buildId: game.profile.activeBuild }).ok).toBe(false);
    const cheap = ENGINES.filter((e) => e.id !== Progression.STARTER_ENGINE && !e.unlock).sort((a, b) => a.price - b.price)[0];
    game.profile.money = cheap.price;
    const r = game.request("BuyEngine", { engineId: cheap.id });
    expect(r.ok, r.reason).toBe(true);
    expect(game.profile.money).toBe(0);
    expect(game.activeBuild()!.engineId).toBe(cheap.id);
    expect(game.profile.buildOrder.length).toBe(2);
  });
});
