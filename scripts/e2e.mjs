// End-to-end check of the built page (index.html) in headless Chromium,
// opened straight from disk (file://) as a player would.
//
// Desktop: start-up, audio unlock, assembly through the Checklist, starting
// and revving with the keyboard, a dyno pull through the Dyno panel, the
// tune editor, parts preview, paint, share code -> visitor stand, units,
// save export, every panel, Esc, and the save surviving a reload.
// Phone (portrait and landscape): bottom bar and sheet, the touch pedal.
//
// Fails (exit code 1) on any failed check, page error or console error.
// Screenshots go to test-results/e2e/.
//
// Needs Playwright with a Chromium build (npm i -D playwright && npx playwright install chromium).

import { createRequire } from "node:module";
import { existsSync, mkdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const require = createRequire(import.meta.url);
let playwright;
try {
  playwright = require("playwright");
} catch {
  console.error("Playwright is not installed: npm i -D playwright && npx playwright install chromium");
  process.exit(2);
}
const { chromium, devices } = playwright;

const root = join(dirname(fileURLToPath(import.meta.url)), "..");
const page_ = join(root, "index.html");
if (!existsSync(page_)) {
  console.error("index.html is missing: run npm run build first.");
  process.exit(2);
}
const shots = join(root, "test-results", "e2e");
mkdirSync(shots, { recursive: true });
const url = (query) => `${pathToFileURL(page_).href}?${query}`;

// Software WebGL so the 3D view runs without a GPU; sound may start without a gesture.
const ARGS = ["--use-gl=angle", "--use-angle=swiftshader", "--enable-unsafe-swiftshader", "--autoplay-policy=no-user-gesture-required"];
const IGNORED_CONSOLE = [/GL Driver Message/, /GPU stall due to ReadPixels/, /WebGL: too many errors/];

let failures = 0;
let passes = 0;
function check(ok, text, detail) {
  if (ok) {
    passes += 1;
    console.log(`  ok   ${text}`);
  } else {
    failures += 1;
    console.log(`  FAIL ${text}${detail !== undefined ? ` (${typeof detail === "string" ? detail : JSON.stringify(detail)})` : ""}`);
  }
  return ok;
}

const byName = (name) => `[data-name="${name}"]`;
const inSheet = (name) => `.sheet ${byName(name)}`;

function watch(page, label) {
  const problems = [];
  page.on("pageerror", (e) => problems.push(`${label} pageerror: ${e.message}`));
  page.on("console", (m) => {
    if (m.type() !== "error") return;
    const text = m.text();
    if (IGNORED_CONSOLE.some((r) => r.test(text))) return;
    problems.push(`${label} console.error: ${text}`);
  });
  return problems;
}

async function waitFor(page, fn, arg, timeout = 15000) {
  try {
    await page.waitForFunction(fn, arg, { timeout, polling: 100 });
    return true;
  } catch {
    return false;
  }
}

/** Runs the game forward (seconds of game time) in small steps, inside the page. */
async function fastForward(page, seconds, until) {
  return page.evaluate(
    ({ seconds, until }) => {
      const ew = window.engineWorkshop;
      const stop = until ? new Function("ew", `return (${until})(ew);`) : undefined;
      const step = 1 / 60;
      for (let t = 0; t < seconds; t += step) {
        ew.game.tick(step);
        ew.state.step(step);
        if (stop && stop(ew)) return true;
      }
      return stop ? stop(ew) : true;
    },
    { seconds, until: until ? until.toString() : undefined },
  );
}

async function openPanel(page, id) {
  const open = await page.evaluate((id) => window.engineWorkshop.ui.openId() === id, id);
  if (!open) await page.click(byName(`Nav_${id}`));
  await page.waitForSelector(`.sheet[data-panel="${id}"]:not(.hidden)`, { timeout: 5000 });
  await page.waitForTimeout(250);
}

async function shot(page, name) {
  await page.screenshot({ path: join(shots, `${name}.png`) });
}

/** Pairs of HUD parts that overlap on screen. Toasts may pass over the hint. */
async function hudClashes(page) {
  return page.evaluate(() => {
    const parts = [".hud-top", ".hud-visitor", ".toast", ".gauges", ".hud-hint", ".modes", ".touch-controls"];
    const boxes = [];
    for (const sel of parts) {
      for (const el of document.querySelectorAll(sel)) {
        if (el.closest(".hidden")) continue;
        const r = el.getBoundingClientRect();
        if (r.width > 0 && r.height > 0 && getComputedStyle(el).display !== "none") boxes.push({ sel, r });
      }
    }
    const out = new Set();
    for (let i = 0; i < boxes.length; i++) {
      for (let j = i + 1; j < boxes.length; j++) {
        const a = boxes[i];
        const b = boxes[j];
        if (a.sel === b.sel) continue;
        const pair = [a.sel, b.sel].sort().join(" x ");
        if (pair === ".hud-hint x .toast") continue;
        if (a.r.left < b.r.right && b.r.left < a.r.right && a.r.top < b.r.bottom && b.r.top < a.r.bottom) out.add(pair);
      }
    }
    return [...out];
  });
}

const telemetry = (page) => page.evaluate(() => window.engineWorkshop.state.telemetry() ?? null);

// ---------------------------------------------------------------------------

async function desktop(browser) {
  console.log("Desktop (1400 x 860)");
  const context = await browser.newContext({ viewport: { width: 1400, height: 860 }, acceptDownloads: true });
  const page = await context.newPage();
  const problems = watch(page, "desktop");
  await page.goto(url("profile=e2e&debug=1"));
  await page.waitForFunction(() => window.engineWorkshop !== undefined, undefined, { timeout: 20000 });

  // Start-up.
  const boot = await page.evaluate(() => ({
    bootHidden: document.getElementById("boot").classList.contains("hidden"),
    nav: document.querySelectorAll(".nav-item").length,
    stage: window.engineWorkshop.stage !== undefined,
    canvas: document.querySelector(".stage-canvas") !== null,
    money: window.engineWorkshop.game.profile.money,
    builds: window.engineWorkshop.game.profile.buildOrder.length,
    css: getComputedStyle(document.querySelector(".nav")).position,
  }));
  check(boot.bootHidden, "start-up message hides once the game runs");
  check(boot.nav === 13, "13 sections in the navigation", boot.nav);
  check(boot.stage && boot.canvas, "3D stage and canvas created");
  check(boot.css === "absolute", "inlined stylesheet applied", boot.css);
  check(boot.builds === 1 && boot.money > 0, "new profile has a starter build and money", boot);
  await shot(page, "desktop-01-start");

  // Audio: unlocked by the first click.
  await page.mouse.click(900, 300);
  const audioReady = await waitFor(page, () => window.engineWorkshop.audio?.status().state === "ready", undefined, 45000);
  const audioStatus = await page.evaluate(() => window.engineWorkshop.audio?.status());
  check(audioReady, "sound unlocks on the first click and the sound banks build", audioStatus);

  // Unlimited money is on for a new player; the rest of this run plays the
  // normal economy, so switch it off with the Settings toggle.
  const unlimited = await page.evaluate(() => ({
    on: window.engineWorkshop.game.profile.settings.sandbox,
    text: document.querySelector(".top-money")?.textContent ?? "",
  }));
  check(unlimited.on === true && unlimited.text === "$∞", "unlimited money is on at the start and shows as $∞", unlimited);
  await openPanel(page, "settings");
  await page.click(`${inSheet("Toggle_sandbox")} .switch`);
  await page.waitForTimeout(300);
  const career = await page.evaluate(() => ({
    on: window.engineWorkshop.game.profile.settings.sandbox,
    text: document.querySelector(".top-money")?.textContent ?? "",
  }));
  check(career.on === false && /^\$[\d,]+$/.test(career.text), "the Settings toggle switches unlimited money off and shows the balance", career);

  // Assembly through the Checklist.
  await openPanel(page, "checklist");
  const before = await page.evaluate(() => window.engineWorkshop.game.profile.money);
  await page.click(inSheet("Assemble"));
  await page.waitForTimeout(300);
  const queued = await page.evaluate(() => {
    const j = window.engineWorkshop.game.jobs();
    return (j.current ? 1 : 0) + j.queued.length;
  });
  check(queued > 5, "Assemble factory parts queues the missing parts", queued);
  await page.waitForTimeout(600);
  const hud = await page.evaluate(() => ({
    job: document.querySelector(".top-job")?.textContent ?? "",
    badge: document.querySelector('[data-name="Nav_jobs"] .badge')?.textContent ?? "",
  }));
  check(hud.job.length > 0 && /\d+s/.test(hud.job), "top bar shows the current job and time left", hud.job);
  check(Number(hud.badge) > 0, "Queue badge counts the jobs", hud.badge);
  await shot(page, "desktop-02-assembling");
  const spent = before - (await page.evaluate(() => window.engineWorkshop.game.profile.money));
  check(spent === 0, "factory parts for an owned engine cost nothing extra", spent);
  await fastForward(page, 900, (ew) => !ew.game.hasWork());
  await page.waitForTimeout(500);
  const assembled = await page.evaluate(() => {
    const ew = window.engineWorkshop;
    return { work: ew.game.hasWork(), start: document.querySelector('[data-name="Start"]').getAttribute("aria-disabled") };
  });
  check(!assembled.work, "all install jobs finish");
  check(assembled.start !== "true", "Start is enabled once the engine is complete", assembled.start);
  await shot(page, "desktop-03-assembled");

  // Start and rev with the keyboard.
  await page.click(byName("Start"));
  const running = await waitFor(page, () => window.engineWorkshop.state.telemetry()?.running === true, undefined, 20000);
  check(running, "engine starts from the HUD Start button");
  await page.waitForTimeout(1500);
  const idle = await telemetry(page);
  check(idle && idle.rpm > 400 && idle.rpm < 1600, "settles near idle", idle && Math.round(idle.rpm));
  const playing = await page.evaluate(() => window.engineWorkshop.audio?.playing() ?? []);
  check(playing.length >= 3, "engine sound layers are playing", playing.length);
  await page.focus(".stage-canvas");
  await page.keyboard.down("w");
  await page.waitForTimeout(1200);
  const revving = await telemetry(page);
  const gauges = await page.evaluate(() => ({
    visible: !document.querySelector(".gauges").classList.contains("hidden"),
    rpm: Number(document.querySelector(".rpm-value").textContent),
    throttle: document.querySelector('[data-name="Throttle"] .meter-value').textContent,
  }));
  await shot(page, "desktop-04-revving");
  const desktopClashes = await hudClashes(page);
  check(desktopClashes.length === 0, "nothing on the HUD overlaps while revving beside an open panel", desktopClashes);
  await page.keyboard.up("w");
  check(revving && revving.throttle > 0.9, "W opens the throttle", revving && revving.throttle);
  check(revving && revving.rpm > (idle?.rpm ?? 0) + 1500, "engine revs up", revving && Math.round(revving.rpm));
  check(gauges.visible && gauges.rpm > 1000, "gauge cluster shows RPM", gauges);
  await page.keyboard.press("Digit3");
  await page.waitForTimeout(800);
  const held = await telemetry(page);
  check(held && Math.abs(held.throttle - 0.3) < 0.02, "number keys hold a part throttle", held && held.throttle);
  await page.keyboard.press("Digit0");
  await page.waitForTimeout(600);

  // The on-screen pedal also works with a mouse (F shows it).
  await page.focus(".stage-canvas");
  await page.keyboard.press("f");
  await page.waitForTimeout(400);
  const desk = await page.evaluate(() => {
    const el = document.querySelector('[data-name="Pedal"]');
    const r = el.getBoundingClientRect();
    return { shown: !el.closest(".touch-controls").classList.contains("hidden"), x: r.left + r.width / 2, top: r.top, bottom: r.bottom };
  });
  check(desk.shown, "F shows the on-screen pedal", desk);
  await page.mouse.move(desk.x, desk.bottom - 4);
  await page.mouse.down();
  await page.mouse.move(desk.x, desk.top + 4, { steps: 5 });
  await page.waitForTimeout(800);
  const mousePedal = await telemetry(page);
  await page.mouse.up();
  check(mousePedal && mousePedal.throttle > 0.85, "dragging the pedal with a mouse opens the throttle", mousePedal && mousePedal.throttle);
  await page.waitForTimeout(500);
  await page.keyboard.press("f");

  // Dyno pull through the Dyno panel.
  await openPanel(page, "dyno");
  const moneyBeforeDyno = await page.evaluate(() => window.engineWorkshop.game.profile.money);
  await page.click(inSheet("RunAbort"));
  const started = await waitFor(page, () => window.engineWorkshop.state.dyno?.active === true, undefined, 5000);
  check(started, "Run dyno starts a run");
  await page.waitForTimeout(800);
  const live = await page.evaluate(() => document.querySelector('.sheet [data-name="Control"] .heading')?.textContent ?? "");
  check(live.length > 0, "dyno panel shows the live phase", live);
  await fastForward(page, 180, (ew) => ew.state.lastDyno?.result !== undefined);
  await page.waitForTimeout(700);
  const result = await page.evaluate(() => {
    const r = window.engineWorkshop.state.lastDyno?.result;
    return r ? { valid: r.valid, reason: r.reason, hp: r.summary?.peakHp, tq: r.summary?.peakTorque, reward: r.reward, records: r.newRecords } : null;
  });
  check(result && result.valid, "dyno run finishes with a valid result", result);
  check(result && result.hp > 80 && result.hp < 400, "starter engine makes a believable peak power", result && result.hp);
  const resultCard = await page.$(inSheet("Result"));
  check(resultCard !== null, "result card is shown");
  const moneyAfterDyno = await page.evaluate(() => window.engineWorkshop.game.profile.money);
  check(moneyAfterDyno > moneyBeforeDyno, "a valid pull pays out", moneyAfterDyno - moneyBeforeDyno);
  const graphInk = await page.evaluate(() => {
    const c = document.querySelector(".sheet .graph-canvas");
    if (!c) return 0;
    const d = c.getContext("2d").getImageData(0, 0, c.width, c.height).data;
    let n = 0;
    for (let i = 0; i < d.length; i += 4) if (d[i] > 200 && d[i + 1] > 100 && d[i + 1] < 170 && d[i + 2] < 80) n += 1;
    return n;
  });
  check(graphInk > 200, "power curve is drawn on the graph", graphInk);
  await shot(page, "desktop-05-dyno");
  const boards = await page.evaluate(() => window.engineWorkshop.game.profile.leaderboards.Overall?.length ?? 0);
  check(boards > 0, "the pull is on the local Overall board", boards);

  // Tune.
  await openPanel(page, "tune");
  await shot(page, "desktop-06-tune");
  const tune = await page.evaluate(() => ({
    cells: document.querySelectorAll(".sheet .map-cell").length,
    settings: document.querySelectorAll('.sheet [data-name^="Setting_"]').length,
  }));
  check(tune.cells > 0 || tune.settings > 0, "tune panel shows maps or settings", tune);
  // The factory ECU only allows a fuel choice; more needs a better ECU.
  const tuneBefore = await page.evaluate(() => JSON.stringify(window.engineWorkshop.game.activeBuild().tunes));
  const fuel = await page.$('.sheet [data-name="Setting_fuelType"] .choice-option:not(.on)');
  if (check(fuel !== null, "factory ECU offers a fuel choice")) {
    await fuel.click();
    await page.waitForTimeout(300);
    const tuneAfter = await page.evaluate(() => JSON.stringify(window.engineWorkshop.game.activeBuild().tunes));
    check(tuneAfter !== tuneBefore, "changing a tune setting changes the saved tune");
  }
  const locked = await page.$eval('.sheet [data-name="Setting_revLimit"] .step', (b) => b.getAttribute("aria-disabled")).catch(() => null);
  check(locked === "true", "rev limit is locked on the factory ECU", locked);
  const blocked = await page.$('.sheet [data-name="Setting_revLimit"] .step');
  if (blocked) {
    await blocked.click({ force: true });
    await page.waitForTimeout(250);
    const toast = await page.evaluate(() => [...document.querySelectorAll(".toast")].map((t) => t.textContent).join(" | "));
    check(/ECU/.test(toast), "pressing a locked control explains why", toast.slice(-80));
  }

  // Fit a Standalone ECU through Parts (the engine must be stopped), then edit maps.
  await page.click(byName("Start")); // the HUD button reads Stop while running
  await waitFor(page, () => !(window.engineWorkshop.state.telemetry()?.running ?? false), undefined, 10000);
  await page.waitForTimeout(300);
  await openPanel(page, "parts");
  await page.click(inSheet("Slot_ECU"));
  await page.waitForTimeout(300);
  const moneyBeforeEcu = await page.evaluate(() => window.engineWorkshop.game.profile.money);
  await page.click('.sheet [data-name="Part_ecu_standalone"] [data-name="Install"]');
  await page.waitForTimeout(300);
  const ecuJobs = await page.evaluate(() => window.engineWorkshop.game.hasWork());
  check(ecuJobs, "Buy & install queues the ECU swap");
  await fastForward(page, 600, (ew) => !ew.game.hasWork());
  await page.waitForTimeout(300);
  const ecu = await page.evaluate(() => ({ id: window.engineWorkshop.game.activeBuild().installed.ECU, money: window.engineWorkshop.game.profile.money }));
  check(ecu.id === "ecu_standalone", "Standalone ECU is installed", ecu.id);
  check(moneyBeforeEcu - ecu.money === 4500, "the ECU is paid for at its catalogue price", moneyBeforeEcu - ecu.money);
  await openPanel(page, "tune");
  await page.click('.sheet [data-name="Sections"] .choice-option:has-text("Maps")');
  await page.waitForTimeout(300);
  const editor = await page.evaluate(() => ({
    cells: document.querySelectorAll(".sheet .map-cell").length,
    locked: document.querySelector(".sheet .map-editor")?.classList.contains("locked") ?? true,
  }));
  check(editor.cells === 96 && !editor.locked, "ignition map editor is open (8 x 12 cells)", editor);
  const ignitionBefore = await page.evaluate(() => {
    const b = window.engineWorkshop.game.activeBuild();
    return JSON.stringify(b.tunes[b.activeTune].ignition);
  });
  // Drag across three cells of one row, then advance them by the coarse step.
  const cells = await page.$$(".sheet .map-cell");
  const first = await cells[40].boundingBox();
  const last = await cells[42].boundingBox();
  await page.mouse.move(first.x + first.width / 2, first.y + first.height / 2);
  await page.mouse.down();
  await page.mouse.move(last.x + last.width / 2, last.y + last.height / 2, { steps: 4 });
  await page.mouse.up();
  const selected = await page.$$eval(".sheet .map-cell.selected", (els) => els.length);
  check(selected === 3, "dragging selects map cells", selected);
  await page.click(inSheet("CoarseUp"));
  await page.waitForTimeout(400);
  const ignitionAfter = await page.evaluate(() => {
    const b = window.engineWorkshop.game.activeBuild();
    return b.tunes[b.activeTune].ignition;
  });
  const beforeRows = JSON.parse(ignitionBefore);
  let changed = 0;
  for (let r = 0; r < ignitionAfter.length; r++) for (let c = 0; c < ignitionAfter[r].length; c++) if (ignitionAfter[r][c] !== beforeRows[r][c]) changed += 1;
  check(changed === 3, "the coarse step changes exactly the selected cells", changed);
  await shot(page, "desktop-06b-maps");
  await page.click('.sheet [data-name="Sections"] .choice-option:has-text("Basics")');
  await page.waitForTimeout(300);
  const revBefore = await page.evaluate(() => {
    const b = window.engineWorkshop.game.activeBuild();
    return b.tunes[b.activeTune].revLimit;
  });
  await page.click('.sheet [data-name="Setting_revLimit"] .step >> nth=0');
  await page.waitForTimeout(300);
  const revAfter = await page.evaluate(() => {
    const b = window.engineWorkshop.game.activeBuild();
    return b.tunes[b.activeTune].revLimit;
  });
  check(revAfter === revBefore - 100, "rev limit adjusts by 100 RPM steps with a tunable ECU", { revBefore, revAfter });

  // Parts: open a slot, preview a part, go back.
  await openPanel(page, "parts");
  // The panel remembers the last slot (the ECU): go back to the list first.
  const backToList = await page.$(inSheet("Back"));
  if (backToList) {
    await backToList.click();
    await page.waitForTimeout(250);
  }
  await page.click(inSheet("Slot_Muffler"));
  await page.waitForTimeout(300);
  const options = await page.$$eval('.sheet [data-name^="Part_"]', (els) => els.length);
  check(options > 1, "muffler slot lists alternatives", options);
  const preview = await page.$(inSheet("Preview"));
  if (preview) {
    await preview.click();
    await page.waitForTimeout(300);
  }
  await shot(page, "desktop-07-parts");
  const back = await page.$(inSheet("Back"));
  if (back) await back.click();

  // Paint.
  await openPanel(page, "paint");
  const colour = await page.$('.sheet [data-name^="Color_"]:not(.on)');
  if (colour) await colour.click();
  const apply = await page.$(inSheet("Apply"));
  const paintBefore = await page.evaluate(() => JSON.stringify(window.engineWorkshop.game.activeBuild().paint ?? {}));
  if (apply) await apply.click();
  await page.waitForTimeout(300);
  const paintAfter = await page.evaluate(() => JSON.stringify(window.engineWorkshop.game.activeBuild().paint ?? {}));
  check(paintAfter !== paintBefore, "applying paint changes the build", paintAfter);
  await shot(page, "desktop-08-paint");

  // Share code -> visitor stand.
  await openPanel(page, "builds");
  await page.click(inSheet("Share"));
  await page.waitForTimeout(300);
  const code = await page.evaluate(() => document.querySelector(".sheet textarea.code-box")?.value ?? "");
  check(/^EW\d\.[A-Za-z0-9_-]+\.[0-9a-f]+$/.test(code.trim()), "Share code produces a build code", code.slice(0, 12));
  await openPanel(page, "boards");
  await page.fill(inSheet("CodeInput"), code);
  await page.click(inSheet("LoadCode"));
  const visiting = await waitFor(page, () => window.engineWorkshop.game.visitor !== undefined, undefined, 5000);
  check(visiting, "a build code loads onto the visitor stand");
  await page.waitForTimeout(400);
  const bar = await page.evaluate(() => !document.querySelector(".hud-visitor").classList.contains("hidden"));
  check(bar, "visitor bar appears");
  const focusNow = await page.evaluate(() => window.engineWorkshop.game.focus);
  if (focusNow !== "visitor") await page.click(`.hud-visitor ${byName("SwitchStand")}`);
  await waitFor(page, () => window.engineWorkshop.game.focus === "visitor", undefined, 3000);
  await page.waitForTimeout(800);
  await shot(page, "desktop-09-visitor");
  const visitorClashes = await hudClashes(page);
  check(visitorClashes.length === 0, "nothing on the HUD overlaps on the visitor stand", visitorClashes);
  await page.click(`.hud-visitor ${byName("LeaveVisitor")}`);
  const left = await waitFor(page, () => window.engineWorkshop.game.visitor === undefined && window.engineWorkshop.game.focus === "own", undefined, 3000);
  check(left, "Leave clears the visitor stand");

  // Units and save export.
  await openPanel(page, "settings");
  const imperial = await page.$('.sheet [data-name="Units"] .choice-option:not(.on)');
  if (imperial) await imperial.click();
  await page.waitForTimeout(300);
  const units = await page.evaluate(() => window.engineWorkshop.game.profile.settings.units);
  check(units === "Imperial", "units switch to Imperial", units);
  const [download] = await Promise.all([page.waitForEvent("download", { timeout: 5000 }).catch(() => null), page.click(inSheet("Export"))]);
  if (check(download !== null, "Export save downloads a file")) {
    const file = await download.path();
    let parsed = null;
    try {
      parsed = JSON.parse(readFileSync(file, "utf8"));
    } catch {
      parsed = null;
    }
    check(parsed !== null && typeof parsed === "object", "exported save is JSON", download.suggestedFilename());
  }
  await shot(page, "desktop-10-settings");

  // Unlimited money back on: everything is free and locked engines can be had.
  await page.click(`${inSheet("Toggle_sandbox")} .switch`);
  await page.waitForTimeout(300);
  const freeBuy = await page.evaluate(() => {
    const ew = window.engineWorkshop;
    const g = ew.game;
    const before = g.profile.money;
    const previous = g.profile.activeBuild;
    const locked = ["v12_shogun", "v10_na_52"].find((id) => !g.profile.ownedEngines[id]);
    const r = locked ? g.request("BuyEngine", { engineId: locked }) : { ok: false, reason: "no locked engine left" };
    // Back to the assembled build for the checks that follow.
    g.request("StopEngine");
    g.request("SelectBuild", { buildId: previous });
    return {
      on: g.profile.settings.sandbox,
      text: document.querySelector(".top-money")?.textContent ?? "",
      ok: r.ok,
      reason: r.reason,
      spent: before - g.profile.money,
    };
  });
  check(freeBuy.on && freeBuy.text === "$∞", "switching unlimited money back on shows $∞", freeBuy);
  check(freeBuy.ok && freeBuy.spent === 0, "with unlimited money a locked engine is free to get", freeBuy);

  // Every panel opens without errors.
  const panels = await page.$$eval(".nav-item", (els) => els.map((e) => e.dataset.name.replace("Nav_", "")));
  for (const id of panels) {
    await openPanel(page, id);
    const info = await page.evaluate(() => ({
      title: document.querySelector(".sheet-title").textContent,
      children: document.querySelector(".sheet .panel")?.querySelectorAll("*").length ?? 0,
    }));
    check(info.title.length > 0 && info.children > 3, `panel "${id}" renders`, info);
    await shot(page, `desktop-panel-${id}`);
  }
  await page.keyboard.press("Escape");
  await page.waitForTimeout(200);
  const closed = await page.evaluate(() => document.querySelector(".sheet").classList.contains("hidden"));
  check(closed, "Esc closes the panel");

  // View modes from the keyboard.
  await page.focus(".stage-canvas");
  await page.keyboard.press("x");
  await page.waitForTimeout(900);
  const exploded = await page.evaluate(() => window.engineWorkshop.stage.modes.exploded);
  check(exploded, "X toggles the exploded view");
  await shot(page, "desktop-11-exploded");
  await page.keyboard.press("x");
  await page.keyboard.press("c");
  await page.waitForTimeout(600);
  const cutaway = await page.evaluate(() => window.engineWorkshop.stage.modes.cutaway);
  check(cutaway, "C toggles the cutaway view");
  await shot(page, "desktop-12-cutaway");
  await page.keyboard.press("c");

  // The save survives a reload.
  const saved = await page.evaluate(() => {
    const ew = window.engineWorkshop;
    ew.game.save();
    const b = ew.game.activeBuild();
    return { money: ew.game.profile.money, installed: Object.keys(b.installed).length, runs: ew.game.profile.stats.dynoRuns ?? null };
  });
  await page.reload();
  await page.waitForFunction(() => window.engineWorkshop !== undefined, undefined, { timeout: 20000 });
  const restored = await page.evaluate(() => {
    const ew = window.engineWorkshop;
    const b = ew.game.activeBuild();
    return { money: ew.game.profile.money, installed: Object.keys(b.installed).length, runs: ew.game.profile.stats.dynoRuns ?? null };
  });
  check(restored.installed === saved.installed && restored.money >= saved.money, "progress is restored after a reload", { saved, restored });

  check(problems.length === 0, "no page or console errors (desktop)", problems.slice(0, 5).join(" | "));
  await context.close();
}

async function phone(browser) {
  console.log("Phone (portrait, then landscape)");
  const device = devices["iPhone 13"];
  const context = await browser.newContext({ ...device, deviceScaleFactor: 2 });
  const page = await context.newPage();
  const problems = watch(page, "phone");
  await page.goto(url("profile=e2e-phone&debug=1"));
  await page.waitForFunction(() => window.engineWorkshop !== undefined, undefined, { timeout: 20000 });
  await page.waitForTimeout(800);
  const layout = await page.evaluate(() => {
    const nav = document.querySelector(".nav").getBoundingClientRect();
    return { compact: document.querySelector(".ui").classList.contains("compact"), navTop: nav.top, navHeight: nav.height, h: innerHeight, touch: window.engineWorkshop.ui.ctx.touch, pedal: window.engineWorkshop.ui.app.control.on };
  });
  check(layout.compact, "small screens use the compact layout", layout);
  check(layout.navTop > layout.h - 90 && layout.navHeight < 90, "navigation is a bottom bar", layout);
  check(layout.touch && layout.pedal, "touch devices start with the on-screen pedal", layout);
  await shot(page, "phone-01-start");

  await page.tap(byName("Nav_checklist"));
  await page.waitForSelector('.sheet[data-panel="checklist"]:not(.hidden)');
  await page.waitForTimeout(300);
  const sheet = await page.evaluate(() => {
    const r = document.querySelector(".sheet").getBoundingClientRect();
    return { top: r.top, bottom: r.bottom, width: r.width, h: innerHeight, w: innerWidth };
  });
  check(sheet.top > sheet.h * 0.25 && Math.abs(sheet.width - sheet.w) < 2, "panel opens as a bottom sheet", sheet);
  await shot(page, "phone-02-sheet");
  await page.tap(inSheet("Assemble"));
  await page.waitForTimeout(300);
  await fastForward(page, 900, (ew) => !ew.game.hasWork());
  await page.tap(byName("CloseSheet"));
  await page.waitForTimeout(300);
  await page.tap(byName("Start"));
  const running = await waitFor(page, () => window.engineWorkshop.state.telemetry()?.running === true, undefined, 20000);
  check(running, "engine starts from a tap");
  await page.waitForTimeout(1200);
  const portraitClashes = await hudClashes(page);
  check(portraitClashes.length === 0, "nothing on the HUD overlaps while running (portrait, with toasts)", portraitClashes);
  const pedalBox = await page.evaluate(() => {
    const el = document.querySelector('[data-name="Pedal"]');
    const r = el.getBoundingClientRect();
    return { visible: !el.closest(".touch-controls").classList.contains("hidden"), x: r.left + r.width / 2, top: r.top, bottom: r.bottom };
  });
  check(pedalBox.visible, "touch pedal is shown", pedalBox);
  // Slide a finger up the pedal (real touch events through the DevTools protocol).
  const cdp = await context.newCDPSession(page);
  const touch = (type, y) => cdp.send("Input.dispatchTouchEvent", { type, touchPoints: y === undefined ? [] : [{ x: pedalBox.x, y }] });
  await touch("touchStart", pedalBox.bottom - 5);
  for (let i = 1; i <= 8; i++) {
    await touch("touchMove", pedalBox.bottom - 5 - ((pedalBox.bottom - pedalBox.top - 12) * i) / 8);
    await page.waitForTimeout(25);
  }
  await page.waitForTimeout(1200);
  const pressed = await telemetry(page);
  await shot(page, "phone-03-pedal");
  await touch("touchEnd");
  check(pressed && pressed.throttle > 0.85 && pressed.rpm > 2500, "sliding the pedal up revs the engine", pressed && { throttle: pressed.throttle, rpm: Math.round(pressed.rpm) });
  await page.waitForTimeout(250);
  // The pedal input drops at once; the electronic throttle body follows with its own lag.
  const pedalAfter = await page.evaluate(() => window.engineWorkshop.input.value);
  const closing = await waitFor(page, () => (window.engineWorkshop.state.telemetry()?.throttle ?? 1) < 0.02, undefined, 5000);
  check(pedalAfter === 0 && closing, "letting go closes the throttle", { pedalAfter, closing });
  // Hold LAUNCH with a second finger-press.
  const launchBox = await page.evaluate(() => {
    const r = document.querySelector('[data-name="Launch"]').getBoundingClientRect();
    return { x: r.left + r.width / 2, y: r.top + r.height / 2 };
  });
  await cdp.send("Input.dispatchTouchEvent", { type: "touchStart", touchPoints: [{ x: launchBox.x, y: launchBox.y }] });
  await page.waitForTimeout(400);
  const launch = await page.evaluate(() => window.engineWorkshop.input.launch);
  await cdp.send("Input.dispatchTouchEvent", { type: "touchEnd", touchPoints: [] });
  await page.waitForTimeout(200);
  const launchOff = await page.evaluate(() => window.engineWorkshop.input.launch);
  check(launch && !launchOff, "LAUNCH works while held", { launch, launchOff });

  await page.setViewportSize({ width: 844, height: 390 });
  await page.waitForTimeout(500);
  const landscapeClashes = await hudClashes(page);
  check(landscapeClashes.length === 0, "nothing on the HUD overlaps while running (landscape)", landscapeClashes);
  // The visitor stand adds a bar and its own gauges.
  const visitorRunning = await page.evaluate(async () => {
    const g = window.engineWorkshop.game;
    const code = g.request("ShareCode").data;
    const loaded = g.request("LoadShareCode", { code }).ok && g.request("Focus", { focus: "visitor" }).ok;
    return loaded && g.request("StartEngine").ok;
  });
  const visitorTurning = visitorRunning && (await waitFor(page, () => window.engineWorkshop.state.telemetry()?.running === true, undefined, 20000));
  await page.waitForTimeout(800);
  const visitorClashes = await hudClashes(page);
  check(visitorTurning && visitorClashes.length === 0, "nothing on the HUD overlaps on the visitor stand (landscape)", { visitorTurning, visitorClashes });
  await shot(page, "phone-04-landscape-visitor");
  const left = await page.evaluate(() => window.engineWorkshop.game.request("LeaveVisitor").ok);
  check(left, "leaves the visitor stand");
  await page.waitForTimeout(300);
  await page.tap(byName("Nav_dyno"));
  await page.waitForSelector('.sheet[data-panel="dyno"]:not(.hidden)');
  await page.waitForTimeout(400);
  const side = await page.evaluate(() => {
    const r = document.querySelector(".sheet").getBoundingClientRect();
    return { left: r.left, width: r.width, top: r.top, w: innerWidth };
  });
  check(side.left === 0 && side.width < side.w * 0.6 && side.top <= 1, "landscape phones get a side sheet", side);
  await shot(page, "phone-05-landscape-sheet");

  check(problems.length === 0, "no page or console errors (phone)", problems.slice(0, 5).join(" | "));
  await context.close();
}

async function everyEngine(browser) {
  console.log("Every engine (build, start, rev, dyno, sound, 3D)");
  const context = await browser.newContext({ viewport: { width: 1200, height: 760 } });
  const page = await context.newPage();
  const problems = watch(page, "engines");
  await page.goto(url("profile=e2e-engines&debug=1"));
  await page.waitForFunction(() => window.engineWorkshop !== undefined, undefined, { timeout: 20000 });
  await page.mouse.click(700, 300);
  await waitFor(page, () => window.engineWorkshop.audio?.status().state === "ready", undefined, 45000);
  await page.evaluate(() => {
    // Enough money and history to buy every engine, the special included.
    const p = window.engineWorkshop.game.profile;
    p.money = 50_000_000;
    p.stats.bestHp = 5000;
    p.stats.buildsCompleted = 50;
  });
  const all =JSON.parse(readFileSync(join(root, "src", "data", "generated", "engines.json"), "utf8")).map((e) => e.id);
  check(all.length === 17, "17 engines in the data", all.length);
  for (const id of all) {
    const prepared = await page.evaluate((id) => {
      const ew = window.engineWorkshop;
      const g = ew.game;
      if (ew.state.dyno) g.request("AbortDyno");
      g.request("StopEngine");
      // The workshop keeps up to 8 builds: clear out the earlier ones.
      for (const buildId of [...g.profile.buildOrder]) {
        if (buildId !== g.profile.activeBuild) {
          const removed = g.request("DeleteBuild", { buildId });
          if (!removed.ok) return { ok: false, step: "delete old build", reason: removed.reason };
        }
      }
      if (!g.profile.ownedEngines[id]) {
        const bought = g.request("BuyEngine", { engineId: id });
        if (!bought.ok) return { ok: false, step: "buy", reason: bought.reason };
      }
      const made = g.request("NewBuild", { engineId: id });
      if (!made.ok) return { ok: false, step: "new build", reason: made.reason };
      const assembled = g.request("AssembleStock");
      if (!assembled.ok) return { ok: false, step: "assemble", reason: assembled.reason };
      for (let i = 0; i < 20000 && g.hasWork(); i++) g.tick(1);
      const started = g.request("StartEngine");
      if (!started.ok) return { ok: false, step: "start", reason: started.reason };
      return { ok: true };
    }, id);
    if (!check(prepared.ok, `${id}: bought, assembled and started`, prepared)) continue;
    const idle = await waitFor(page, () => {
      const t = window.engineWorkshop.state.telemetry();
      return t?.running === true && t.rpm > 400;
    }, undefined, 20000);
    // Rev it through the real input path (keyboard), then let the sound settle.
    await page.focus(".stage-canvas");
    await page.keyboard.down("w");
    await page.waitForTimeout(900);
    const rev = await telemetry(page);
    const layers = await page.evaluate(() => window.engineWorkshop.audio?.playing().length ?? 0);
    await page.keyboard.up("w");
    await page.waitForTimeout(300);
    await page.evaluate(() => window.engineWorkshop.stage.resetCamera());
    await page.waitForTimeout(600);
    await shot(page, `engine-${id}`);
    check(idle && rev && rev.rpm > 1500, `${id}: idles and revs`, rev && Math.round(rev.rpm));
    check(layers >= 3, `${id}: engine sound plays`, layers);
    const result = await page.evaluate(() => {
      const ew = window.engineWorkshop;
      const g = ew.game;
      const started = g.request("RunDyno");
      if (!started.ok) return { ok: false, reason: started.reason };
      for (let i = 0; i < 60 * 240; i++) {
        g.tick(1 / 60);
        ew.state.step(1 / 60);
        if (ew.state.lastDyno?.result && !ew.state.dyno) break;
      }
      const r = ew.state.lastDyno?.result;
      return r ? { ok: r.valid, reason: r.reason, hp: Math.round(r.summary?.peakHp ?? 0), tq: Math.round(r.summary?.peakTorque ?? 0), failure: r.failure } : { ok: false, reason: "no result" };
    });
    check(result.ok && result.hp > 50, `${id}: valid dyno pull`, result);
    // Stop and let it spin down: the game refuses work on a turning engine.
    const stopped = await page.evaluate(() => {
      const ew = window.engineWorkshop;
      ew.game.request("StopEngine");
      for (let i = 0; i < 30 * 30; i++) {
        ew.game.tick(1 / 30);
        const t = ew.state.telemetry();
        if (!t || (!t.running && !t.cranking && t.rpm < 1)) return true;
      }
      return false;
    });
    check(stopped, `${id}: stops and spins down`);
  }
  check(problems.length === 0, "no page or console errors (every engine)", problems.slice(0, 5).join(" | "));
  await context.close();
}

async function noWebgl(browser) {
  console.log("Without WebGL");
  const context = await browser.newContext({ viewport: { width: 1100, height: 700 } });
  await context.addInitScript(() => {
    const original = HTMLCanvasElement.prototype.getContext;
    HTMLCanvasElement.prototype.getContext = function (kind, ...rest) {
      if (typeof kind === "string" && kind.startsWith("webgl")) return null;
      return original.call(this, kind, ...rest);
    };
  });
  const page = await context.newPage();
  const problems = watch(page, "no-webgl");
  await page.goto(url("profile=e2e-nogl&debug=1"));
  await page.waitForFunction(() => window.engineWorkshop !== undefined, undefined, { timeout: 20000 });
  await page.waitForTimeout(500);
  const state = await page.evaluate(() => ({ stage: window.engineWorkshop.stage !== undefined, fallback: document.querySelector('[data-name="NoWebGL"]') !== null }));
  check(!state.stage && state.fallback, "shows a message and keeps the menus working", state);
  await openPanel(page, "engines");
  await shot(page, "nowebgl-01");
  check(problems.length === 0, "no page errors without WebGL", problems.slice(0, 5).join(" | "));
  await context.close();
}

// E2E_ONLY=desktop,phone runs only the named sections (all of them by default).
const SECTIONS = { desktop, phone, everyEngine, noWebgl };
const only = (process.env.E2E_ONLY ?? "").split(",").filter(Boolean);
for (const name of only) {
  if (!(name in SECTIONS)) throw new Error(`Unknown E2E_ONLY section "${name}" (have ${Object.keys(SECTIONS).join(", ")}).`);
}
const browser = await chromium.launch({ args: ARGS });
try {
  for (const [name, run] of Object.entries(SECTIONS)) {
    if (only.length === 0 || only.includes(name)) await run(browser);
  }
} catch (err) {
  failures += 1;
  console.log(`  FAIL unexpected error: ${err && err.stack ? err.stack : err}`);
} finally {
  await browser.close();
}
console.log(`\n${passes} passed, ${failures} failed. Screenshots: ${shots.replace(root + "/", "")}/`);
process.exit(failures === 0 ? 0 : 1);
