// Interface logic that does not need a browser: HUD text and warning lights,
// throttle input, graph scales, map editing, layout insets and the camera
// projection, and the helpers the panels are built from. The full page is
// checked in a real browser by scripts/e2e.mjs.

import { describe, expect, it } from "vitest";
import { ENGINE_BY_ID } from "../src/data/engines";
import { Game, MemoryStore } from "../src/game/game";
import * as Share from "../src/game/share";
import * as Compat from "../src/sim/compatibility";
import { hpFromTorque } from "../src/util/units";
import { MAX_FRAME, audioStatusText, profileFrom } from "../src/ui/boot";
import * as Fmt from "../src/ui/fmt";
import { niceMax, tickLabel, ticks } from "../src/ui/graph";
import { ERROR_TOAST_SECONDS, MAX_TOASTS, TOAST_SECONDS, boostScale, hint, indicators, rpmScale, startState, topBar } from "../src/ui/hud";
import { FALL_RATE, RISE_RATE, advance, pedalValue, target } from "../src/ui/input";
import { SECTIONS, SHORTCUTS, coveredInsets, isCompact, needsRefresh, typing } from "../src/ui/interface";
import { adjust, locate } from "../src/ui/mapEditor";
import { activeBuild, projected } from "../src/ui/panel";
import { EDGE_COLORS, diagram, wrap } from "../src/ui/panels/airflow";
import { rows } from "../src/ui/panels/checklist";
import { PHASES, curve, peaks } from "../src/ui/panels/dyno";
import { readings } from "../src/ui/panels/engine";
import { describe as describeJob, progress as jobProgress } from "../src/ui/panels/jobs";
import { challenges, claimable } from "../src/ui/panels/progress";
import { CONTROLS, saveFileName } from "../src/ui/panels/settings";
import { SETTINGS, applicable, range, requiredTier } from "../src/ui/panels/tune";
import { UiState, detailsSignature } from "../src/ui/state";
import { fovFor, projectionFor } from "../src/view/stage";

const T0 = 1_800_000_000;

function newGame(): { game: Game; state: UiState; clock: { t: number } } {
  const clock = { t: T0 };
  const game = new Game({ store: new MemoryStore(), clock: () => clock.t });
  // The panels are tested against the normal career economy (unlimited money is on by default).
  expect(game.request("SetSettings", { sandbox: false }).ok).toBe(true);
  return { game, state: new UiState(game), clock };
}

function finishJobs(game: Game): void {
  for (let i = 0; i < 10000 && game.hasWork(); i++) game.tick(1);
}

function run(game: Game, seconds: number, until?: () => boolean): void {
  for (let t = 0; t < seconds; t += 1 / 30) {
    game.tick(1 / 30);
    if (until?.()) return;
  }
}

/** A complete starter engine, idling. */
function running(): { game: Game; state: UiState } {
  const { game, state } = newGame();
  expect(game.request("AssembleStock").ok).toBe(true);
  finishJobs(game);
  expect(game.request("StartEngine").ok).toBe(true);
  run(game, 6, () => state.telemetry()?.running === true && state.telemetry()!.rpm > 500);
  return { game, state };
}

describe("HUD", () => {
  it("scales the RPM bar past the redline to the next thousand", () => {
    expect(rpmScale(7200)).toBe(9000);
    expect(rpmScale(4500)).toBe(6000);
    expect(rpmScale(0)).toBe(2000);
    for (const redline of [3000, 4200, 6800, 8500, 9400]) expect(rpmScale(redline)).toBeGreaterThan(redline);
  });

  it("scales the boost bar a quarter above the target", () => {
    expect(boostScale(0, 0)).toBe(100);
    expect(boostScale(100, 40)).toBe(125);
    expect(boostScale(100, 180)).toBe(200);
  });

  it("lights only the warnings that apply, in a fixed order", () => {
    expect(indicators({})).toEqual([]);
    expect(indicators({ failed: true, limiter: true, launch: true }).map((l) => l.key)).toEqual(["failed", "limiter", "launch"]);
    expect(indicators({ cutFraction: 0.3 }).map((l) => l.key)).toEqual(["cut"]);
    // A limiter or launch cut is not reported twice.
    expect(indicators({ cutFraction: 0.3, limiter: true }).map((l) => l.key)).toEqual(["limiter"]);
    expect(indicators({ knockRetard: 2 }).map((l) => l.key)).toEqual(["knock"]);
    expect(indicators({ surge: 0.5 }).map((l) => l.key)).toEqual(["surge"]);
    expect(indicators({ coolant: 112 }).map((l) => l.key)).toEqual(["hot"]);
    expect(indicators({ running: true, rpm: 3000, oilPressure: 0.2 }).map((l) => l.key)).toEqual(["oil"]);
    expect(indicators({ running: false, rpm: 0, oilPressure: 0 })).toEqual([]);
  });

  it("shows unlimited money in the sandbox and lets every price through", () => {
    const { game, state } = newGame();
    game.profile.money = 0;
    expect(state.money()).toBe(0);
    expect(game.request("SetSettings", { sandbox: true }).ok).toBe(true);
    expect(state.unlimitedMoney()).toBe(true);
    expect(topBar(state).money).toBe("$∞");
    expect(state.money()).toBeGreaterThan(1e15);
    expect(game.request("SetSettings", { sandbox: false }).ok).toBe(true);
    expect(topBar(state).money).toBe(Fmt.money(0));
  });

  it("follows the core loop in the top bar, hint and Start button", () => {
    const { game, state } = newGame();
    const info = activeBuild(state)!;
    const [done, total] = Compat.progress(info.engine, info.build.installed);
    const bar = topBar(state);
    expect(bar.money).toBe(Fmt.money(game.profile.money));
    expect(bar.build).toBe(info.build.name === info.engine.name ? info.engine.name : `${info.build.name}  ·  ${info.engine.name}`);
    expect(bar.progress).toBe(`${done}/${total}`);
    expect(bar.job).toBe("");
    expect(hint(state, false, false, undefined)).toMatch(/Checklist/);
    const [, missing] = Compat.canStart(info.engine, info.build.installed);
    expect(startState(state, undefined)).toEqual(["Start", false, missing[0]]);

    expect(game.request("AssembleStock").ok).toBe(true);
    expect(topBar(state).job).toMatch(/^(Install|Swap) .+ \d+s {2}\(\+\d+\)$/);
    expect(hint(state, false, false, undefined)).toBeUndefined();
    expect(startState(state, undefined)).toEqual(["Start", false, "Wait for the installation work to finish."]);

    finishJobs(game);
    expect(topBar(state).job).toBe("");
    expect(topBar(state).progress).toBe(`${total}/${total}`);
    expect(startState(state, undefined)).toEqual(["Start", true, undefined]);
    expect(hint(state, false, false, undefined)).toMatch(/Start/);
    expect(hint(state, false, true, undefined)).toMatch(/Tap Start/);
  });

  it("offers Stop while the engine runs, but not during a dyno run", () => {
    const { game, state } = running();
    const t = state.telemetry();
    expect(startState(state, t)).toEqual(["Stop", true, undefined]);
    expect(hint(state, false, false, t)).toMatch(/W to rev/);
    expect(hint(state, false, true, t)).toMatch(/Tap Pedal/);
    expect(hint(state, true, true, t)).toMatch(/Slide the pedal/);
    expect(game.request("RunDyno").ok).toBe(true);
    state.step(1);
    const [label, ok, reason] = startState(state, state.telemetry());
    expect(label).toBe("Stop");
    expect(ok).toBe(false);
    expect(reason).toMatch(/Abort the dyno run/);
  });

  it("talks about the visitor's engine on the visitor stand", () => {
    const { game, state } = running();
    const code = game.request("ShareCode");
    expect(code.ok).toBe(true);
    expect(Share.PREFIX).toBe("EW1");
    expect(game.request("LoadShareCode", { code: code.data as string }).ok).toBe(true);
    expect(game.request("Focus", { focus: "visitor" }).ok).toBe(true);
    expect(hint(state, false, false, state.telemetry())).toMatch(/visit/i);
  });

  it("keeps toasts brief and errors a little longer", () => {
    expect(ERROR_TOAST_SECONDS).toBeGreaterThan(TOAST_SECONDS);
    expect(MAX_TOASTS).toBeGreaterThanOrEqual(3);
  });
});

describe("throttle input", () => {
  it("uses the strongest source, clamped to 0..1", () => {
    expect(target({ key: 0, hold: 0.3, gamepad: 0.5, pedal: 0, launch: false })).toBe(0.5);
    expect(target({ key: 1, hold: 0, gamepad: 0, pedal: 0, launch: false })).toBe(1);
    expect(target({ key: 0, hold: 0, gamepad: 2, pedal: -1, launch: false })).toBe(1);
    expect(target({ key: 0, hold: 0, gamepad: 0, pedal: 0, launch: true })).toBe(0);
  });

  it("moves the pedal at a finite rate without overshooting", () => {
    expect(advance(0, 1, 0.1)).toBeCloseTo(RISE_RATE * 0.1);
    expect(advance(1, 0, 0.05)).toBeCloseTo(1 - FALL_RATE * 0.05);
    expect(advance(0.9, 1, 1)).toBe(1);
    expect(advance(0.1, 0, 1)).toBe(0);
    expect(advance(0.4, 0.4, 0.1)).toBe(0.4);
  });

  it("maps a pointer on the pedal to pedal travel (top = full)", () => {
    expect(pedalValue(100, 100, 200)).toBe(1);
    expect(pedalValue(300, 100, 200)).toBe(0);
    expect(pedalValue(200, 100, 200)).toBe(0.5);
    expect(pedalValue(50, 100, 200)).toBe(1);
    expect(pedalValue(400, 100, 200)).toBe(0);
    expect(pedalValue(150, 100, 0)).toBe(0);
    expect(pedalValue(Number.NaN, 100, 200)).toBe(0);
  });
});

describe("graph scales", () => {
  it("chooses round ticks", () => {
    expect(ticks(0, 200, 4)).toEqual([0, 50, 100, 150, 200]);
    expect(ticks(1000, 7000, 6)).toEqual([1000, 2000, 3000, 4000, 5000, 6000, 7000]);
    expect(ticks(5, 5, 4)).toEqual([5]);
  });

  it("leaves headroom above the data", () => {
    expect(niceMax(0)).toBe(1);
    expect(niceMax(145)).toBe(200);
    expect(niceMax(95)).toBe(100);
    for (const v of [3, 47, 145.2, 512, 1999]) expect(niceMax(v)).toBeGreaterThanOrEqual(v * 1.05);
  });

  it("labels ticks without misleading rounding", () => {
    expect(tickLabel(7000)).toBe("7.0k");
    expect(tickLabel(2500)).toBe("2.5k");
    expect(tickLabel(150)).toBe("150");
    expect(tickLabel(0.5)).toBe("0.5");
    expect(tickLabel(0)).toBe("0");
  });
});

describe("map editor", () => {
  it("locates a value on an axis", () => {
    expect(locate([0, 1000, 2000], 1500)).toBe(1.5);
    expect(locate([0, 1000, 2000], -50)).toBe(0);
    expect(locate([0, 1000, 2000], 5000)).toBe(2);
    expect(locate([], 5)).toBe(0);
  });

  it("nudges only the selected cells, rounded and clamped", () => {
    const get = (r: number, c: number): number => r * 10 + c;
    expect(adjust(get, new Set(["0,1", "1,2"]), 0.5, 0, 100, 0.5)).toEqual([
      [0, 1, 1.5],
      [1, 2, 12.5],
    ]);
    expect(adjust(() => 99.8, new Set(["0,0"]), 1, 0, 100, 0.5)).toEqual([[0, 0, 100]]);
    expect(adjust(() => 100, new Set(["0,0"]), 1, 0, 100, 0.5)).toEqual([]);
    expect(adjust(() => 0.873, new Set(["2,3"]), 0.01, 0.6, 1.2, 0.01)).toEqual([[2, 3, 0.885]]);
    expect(adjust(get, new Set(["x", "1;2"]), 1, 0, 100, 0.5)).toEqual([]);
  });
});

describe("page layout", () => {
  it("lists the 13 sections once, Builds first and Settings last", () => {
    const ids = SECTIONS.map((s) => s.id);
    expect(ids.length).toBe(13);
    expect(new Set(ids).size).toBe(13);
    expect(ids[0]).toBe("builds");
    expect(ids[12]).toBe("settings");
    expect(ids).toEqual(["builds", "engines", "checklist", "parts", "jobs", "engine", "tune", "dyno", "turbo", "paint", "boards", "progress", "settings"]);
  });

  it("switches to the compact layout on small screens", () => {
    expect(isCompact(1400, 860)).toBe(false);
    expect(isCompact(390, 844)).toBe(true);
    expect(isCompact(844, 390)).toBe(true);
    expect(isCompact(1024, 768)).toBe(false);
  });

  it("refreshes a panel only for what it watches", () => {
    const watches = new Set(["builds", "jobs"]);
    expect(needsRefresh(watches, new Set(["money"]))).toBe(false);
    expect(needsRefresh(watches, new Set(["money", "jobs"]))).toBe(true);
    expect(needsRefresh(watches, new Set(["all"]))).toBe(true);
  });

  it("measures what the menus cover, so the 3D view can centre the engine in the rest", () => {
    const box = (left: number, top: number, width: number, height: number) => ({ left, top, width, height, right: left + width, bottom: top + height });
    // Desktop: the rail and the side sheet cover from the left.
    expect(coveredInsets(box(0, 0, 92, 860), box(92, 0, 460, 860), 1400, 860)).toEqual([552, 0]);
    expect(coveredInsets(box(0, 0, 92, 860), undefined, 1400, 860)).toEqual([92, 0]);
    // Phone portrait: the bottom bar and the bottom sheet cover from the bottom.
    expect(coveredInsets(box(0, 608, 390, 56), box(0, 183, 390, 425), 390, 664)).toEqual([0, 481]);
    // Phone landscape: the bottom bar from the bottom, the side sheet from the left.
    expect(coveredInsets(box(0, 340, 844, 50), box(0, 0, 440, 340), 844, 390)).toEqual([440, 50]);
  });

  it("has the documented shortcuts", () => {
    expect(SHORTCUTS).toMatchObject({ KeyG: "frame", KeyF: "pedal", KeyX: "exploded", KeyC: "cutaway", KeyZ: "slowMotion", Escape: "close" });
    expect(CONTROLS.map(([k]) => k)).toEqual(expect.arrayContaining(["W", "Space", "F", "G", "Esc"]));
    expect(typing(null)).toBe(false);
  });
});

describe("camera projection", () => {
  it("widens the view on tall screens, continuously", () => {
    expect(fovFor(1.6)).toBe(50);
    expect(fovFor(1)).toBe(50);
    expect(fovFor(0.55)).toBe(62);
    expect(fovFor(0.775)).toBeCloseTo(56);
  });

  it("is a plain centred view with nothing covered", () => {
    const p = projectionFor(1400, 860, 0, 0);
    expect(p.offset).toBeUndefined();
    expect(p.aspect).toBeCloseTo(1400 / 860);
    expect(p.fov).toBe(50);
  });

  it("centres the uncovered area and frames it like a whole window", () => {
    for (const [w, h, left, bottom] of [
      [1400, 860, 552, 0],
      [390, 664, 0, 481],
      [844, 390, 440, 50],
    ]) {
      const p = projectionFor(w, h, left, bottom);
      const o = p.offset!;
      const cx = left + (w - left) / 2;
      const cy = (h - bottom) / 2;
      // The projection centre is the middle of the uncovered area.
      expect(o.x + cx).toBeCloseTo(o.fullWidth / 2);
      expect(o.y + cy).toBeCloseTo(o.fullHeight / 2);
      expect(p.aspect).toBeCloseTo(o.fullWidth / o.fullHeight);
      // The uncovered area spans the field of view a window of its shape would get.
      const visibleTan = (Math.tan(((p.fov / 2) * Math.PI) / 180) * (h - bottom)) / o.fullHeight;
      expect(visibleTan).toBeCloseTo(Math.tan(((fovFor((w - left) / (h - bottom)) / 2) * Math.PI) / 180));
      // The canvas lies inside the virtual image.
      expect(o.x).toBeGreaterThanOrEqual(0);
      expect(o.y).toBeGreaterThanOrEqual(0);
      expect(o.x + w).toBeLessThanOrEqual(o.fullWidth + 1e-9);
      expect(o.y + h).toBeLessThanOrEqual(o.fullHeight + 1e-9);
    }
  });
});

describe("start-up", () => {
  it("describes every audio state", () => {
    expect(audioStatusText({ state: "locked", loading: 0, worker: false })).toMatch(/first click/);
    expect(audioStatusText({ state: "loading", loading: 2, worker: true })).toMatch(/2 groups left/);
    expect(audioStatusText({ state: "loading", loading: 1, worker: true })).toMatch(/1 group left/);
    expect(audioStatusText({ state: "ready", loading: 0, worker: true })).toBe("Sound is on.");
    expect(audioStatusText({ state: "ready", loading: 0, worker: false })).toMatch(/main thread/);
    expect(audioStatusText({ state: "unsupported", loading: 0, worker: false })).toMatch(/no Web Audio/);
    expect(audioStatusText({ state: "error", loading: 0, error: "blocked", worker: false })).toMatch(/blocked/);
  });

  it("reads the save slot from the address, rejecting odd names", () => {
    expect(profileFrom("?profile=test-1")).toBe("test-1");
    expect(profileFrom("?profile=Bad!")).toBe("main");
    expect(profileFrom("?profile=../x")).toBe("main");
    expect(profileFrom("")).toBe("main");
  });

  it("limits how far one frame animates", () => {
    expect(MAX_FRAME).toBeLessThanOrEqual(0.1);
  });
});

describe("panel helpers", () => {
  it("formats live readings with the unit setting", () => {
    const t = { rpm: 5252, torque: 200, throttle: 1, coolant: 90, oil: 100, oilPressure: 4, egt: 800, lambda: 0.9, map: 101.325 };
    const metric = Object.fromEntries(readings(t, "Metric", false));
    const imperial = Object.fromEntries(readings(t, "Imperial", false));
    expect(metric["Engine speed"]).toBe("5,252 RPM");
    expect(metric.Power).toBe(Fmt.power(hpFromTorque(200, 5252), "Metric"));
    expect(metric.Torque).toBe("200 Nm");
    expect(imperial.Torque).toBe("148 lb-ft");
    expect(metric.Coolant).toBe("90 °C");
    expect(imperial.Coolant).toBe("194 °F");
    expect(Fmt.powerShort(145.6)).toBe("146 hp");
    // The simulation reports lambda 99 when no fuel is injected.
    expect(Fmt.lambda(99, true)).toBe("No fuel (cut)");
    expect(Fmt.lambdaShort(99)).toBe("cut");
    expect(Fmt.lambdaShort(0.92)).toBe("λ 0.92");
    expect(Fmt.lambda(1, false)).toBe("λ 1.00 (14.7:1)");
  });

  it("builds dyno curves and finds their peaks", () => {
    expect(curve(undefined)).toEqual([]);
    const samples = [
      { rpm: 4000, torque: 190, hp: 110, boost: 0 },
      { rpm: 2000, torque: 180, hp: 50, boost: 0 },
      { rpm: 6000, torque: 170, hp: 145, boost: 0 },
    ];
    const points = curve(samples as never);
    expect(points.map((p) => p[0])).toEqual([2000, 4000, 6000]);
    expect(peaks(points)).toEqual([145, 6000, 190, 4000]);
    expect(Object.keys(PHASES)).toEqual(expect.arrayContaining(["Warmup", "Sweep", "Cooldown", "Done", "Aborted"]));
  });

  it("reports job progress in game time", () => {
    expect(jobProgress({ startedAt: 10, endsAt: 20 }, 15)).toEqual([0.5, 5]);
    expect(jobProgress({ startedAt: 10, endsAt: 20 }, 5)).toEqual([0, 15]);
    expect(jobProgress({ startedAt: 10, endsAt: 20 }, 25)).toEqual([1, 0]);
    const { game, state } = newGame();
    game.request("AssembleStock");
    const current = state.jobs.current!;
    expect(describeJob(current, activeBuild(state)!.engine)).toMatch(/^(Install|Swap) /);
  });

  it("lists every slot in the checklist and sees a complete engine", () => {
    const { game, state } = newGame();
    const engine = activeBuild(state)!.engine;
    const before = rows(engine, activeBuild(state)!.build.installed);
    expect(before.length).toBe(24);
    expect(before.some((r) => r.status === "Missing" || r.status === "Ready")).toBe(true);
    game.request("AssembleStock");
    // While jobs are queued, the projected parts already include them.
    const plan = projected(activeBuild(state)!.build, state.jobs);
    expect(Compat.canStart(engine, plan)[0]).toBe(true);
    finishJobs(game);
    const after = rows(engine, activeBuild(state)!.build.installed);
    expect(after.every((r) => r.status === "Installed" || r.status === "NotRequired")).toBe(true);
  });

  it("draws the airflow path of NA and turbo builds", () => {
    const { game, state } = newGame();
    game.request("AssembleStock");
    finishJobs(game);
    const na = activeBuild(state)!;
    const [nodes, edges] = diagram(na.engine, na.spec!);
    expect(nodes.length).toBeGreaterThan(3);
    for (const e of edges) {
      expect(nodes.some((n) => n.id === e.from)).toBe(true);
      expect(nodes.some((n) => n.id === e.to)).toBe(true);
      expect(EDGE_COLORS[e.kind]).toBeDefined();
    }
    // NA: no compressor, wastegate or blow-off path.
    expect(edges.some((e) => e.kind === "bypass" || e.kind === "vent")).toBe(false);
    expect(nodes.some((n) => n.id.startsWith("comp"))).toBe(false);

    game.profile.money = 10_000_000;
    expect(game.request("BuyEngine", { engineId: "i4_t_20" }).ok).toBe(true);
    expect(game.request("NewBuild", { engineId: "i4_t_20" }).ok).toBe(true);
    game.request("AssembleStock");
    finishJobs(game);
    const turbo = activeBuild(state)!;
    expect(turbo.engine.id).toBe("i4_t_20");
    const [tNodes, tEdges] = diagram(turbo.engine, turbo.spec!);
    expect(tNodes.some((n) => n.id.startsWith("comp"))).toBe(true);
    expect(tEdges.some((e) => e.from === "filter" && e.to.startsWith("comp"))).toBe(true);
    expect(tNodes.length).toBeGreaterThan(nodes.length);
  });

  it("wraps diagram labels to two lines", () => {
    expect(wrap("Exhaust manifold", 20)).toEqual(["Exhaust manifold"]);
    expect(wrap("Front mount intercooler core", 12)).toEqual(["Front mount", "intercooler"]);
  });

  it("shows tune settings that apply, with ECU-tier ranges", () => {
    const na = ENGINE_BY_ID.i4_na_20;
    const keys = applicable(na, undefined).map((s) => s.key);
    expect(keys).toContain("revLimit");
    expect(keys).not.toContain("antiLag");
    const diesel = ENGINE_BY_ID.d4_20;
    expect(applicable(diesel, undefined).some((s) => s.key === "launchMode")).toBe(false);
    expect(requiredTier("revLimit")).toBeGreaterThanOrEqual(1);
    const [lo1, hi1] = range(na, 1, "revLimit");
    const [lo3, hi3] = range(na, 3, "revLimit");
    expect(lo1).toBeLessThan(hi1);
    expect(hi3).toBeGreaterThanOrEqual(hi1);
    expect(lo3).toBe(lo1);
    for (const s of SETTINGS) expect(s.help.length).toBeGreaterThan(10);
  });

  it("counts claimable rewards for the badge", () => {
    const { game, state } = newGame();
    const list = challenges(game.profile, state.now());
    expect(list.length).toBeGreaterThan(0);
    for (const c of list) expect(c.completed).toBe(false);
    // A fresh profile can claim its daily reward.
    expect(claimable(game.profile, state.now())).toBe(1);
    expect(game.request("ClaimDaily").ok).toBe(true);
    expect(claimable(game.profile, state.now())).toBe(0);
  });

  it("names exported saves by date", () => {
    expect(saveFileName(new Date(2026, 0, 5))).toBe("engine-workshop-save-2026-01-05.json");
  });

  it("only refreshes engine panels for changes a player can see", () => {
    const { state } = running();
    const a = detailsSignature(state.details);
    expect(a).toBe(detailsSignature(state.details));
    expect(detailsSignature(undefined)).toBe("");
  });
});
