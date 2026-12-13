// The always-on layer of the interface:
//   * top bar: money, active build, assembly progress, current install job;
//   * the visitor bar while a shared build is loaded;
//   * next-step hint (Settings > Show hints);
//   * gauge cluster for the engine being looked at: RPM with the redline,
//     throttle, boost, temperatures, mixture, power and the limiter / launch
//     / knock / cut / surge / overheat / oil warning lights;
//   * mode buttons: frame, start / stop, pedal, and the exploded, cutaway
//     and slow-motion views;
//   * the on-screen pedal (slide up to open) and launch button (hold);
//   * toasts.

import { ENGINE_BY_ID } from "../data/engines";
import * as Compat from "../sim/compatibility";
import type { Snapshot } from "../sim/engineSimulation";
import * as Units from "../util/units";
import type { ViewMode } from "../view/stage";
import { button, clear, h, pill, setEnabled, trackDrag } from "./dom";
import * as Fmt from "./fmt";
import { type ThrottleInput, pedalValue } from "./input";
import { type Ctx, activeBuild, focusedBuild } from "./panel";
import { PHASES } from "./panels/dyno";
import { describe as describeJob, progress as jobProgress } from "./panels/jobs";
import type { UiState } from "./state";
import { colors, statusColor } from "./theme";

export const TOAST_SECONDS = 4.5;
export const ERROR_TOAST_SECONDS = 6.5;
export const MAX_TOASTS = 4;
/** Seconds between top bar / button refreshes. */
export const REFRESH = 0.2;

/** Full scale of the RPM bar: the next thousand above the redline + 12 %. */
export function rpmScale(redline: number): number {
  return Math.max(1000, Math.ceil((Math.max(redline, 1000) * 1.12) / 1000) * 1000);
}

/** Full scale of the boost bar (kPa gauge): a quarter above the target. */
export function boostScale(targetKpa: number, boost: number): number {
  return Math.max(100, Math.ceil(Math.max(targetKpa * 1.25, boost) / 25) * 25);
}

export interface Indicator {
  key: string;
  text: string;
  color: string;
}

/** Warning lights for a snapshot, in a fixed order. */
export function indicators(t: Partial<Snapshot>): Indicator[] {
  const out: Indicator[] = [];
  const add = (key: string, text: string, color: string): void => {
    out.push({ key, text, color });
  };
  if (t.failed) add("failed", "FAILED", colors.danger);
  if (t.limiter) add("limiter", "LIMITER", colors.warn);
  if (t.launch) add("launch", "LAUNCH", colors.accent);
  if ((t.knockRetard ?? 0) > 0.5 || (t.knock ?? 0) > 0.35) add("knock", "KNOCK", colors.danger);
  if ((t.cutFraction ?? 0) > 0.05 && !t.limiter && !t.launch) add("cut", "FUEL CUT", colors.warn);
  if ((t.surge ?? 0) > 0.3) add("surge", "SURGE", colors.warn);
  if ((t.coolant ?? 0) > 108 || (t.oil ?? 0) > 135) add("hot", "HOT", colors.danger);
  if (t.running && (t.rpm ?? 0) > 400 && (t.oilPressure ?? 0) < 0.6) add("oil", "LOW OIL", colors.danger);
  return out;
}

export interface TopBar {
  money: string;
  build: string;
  progress: string;
  job: string;
}

/** Top bar text for the own profile. */
export function topBar(state: UiState): TopBar {
  const out: TopBar = { money: state.unlimitedMoney() ? "$∞" : Fmt.money(state.money()), build: "No build selected", progress: "", job: "" };
  const info = activeBuild(state);
  if (info) {
    out.build = info.build.name === info.engine.name ? info.build.name : `${info.build.name}  ·  ${info.engine.name}`;
    const [done, total] = Compat.progress(info.engine, info.build.installed);
    out.progress = `${done}/${total}`;
  }
  const current = state.jobs.current;
  if (current) {
    const [, remaining] = jobProgress(current, state.time());
    const queued = state.jobs.queued.length;
    out.job = `${describeJob(current, info?.engine)}  ${Math.ceil(remaining)}s${queued > 0 ? `  (+${queued})` : ""}`;
  }
  return out;
}

/** The next thing to do in the core loop (undefined: nothing to suggest). */
export function hint(state: UiState, controlOn: boolean, touch: boolean, t: Snapshot | undefined): string | undefined {
  if (state.visiting()) {
    const running = t !== undefined && (t.running || t.cranking);
    return running
      ? "This is the visitor's engine: rev it, run it on the Dyno or copy its tune (Tune tab). My stand takes you back."
      : "You are looking at a visiting build. Start it, or go back with My stand.";
  }
  const info = activeBuild(state);
  if (!info) return "Open Builds to start a project on your engine stand.";
  if (state.jobs.current) return undefined;
  const [canStart] = Compat.canStart(info.engine, info.build.installed);
  if (!canStart) {
    const [done, total] = Compat.progress(info.engine, info.build.installed);
    return done === 0
      ? "Open the Checklist and press Assemble factory parts, or fit parts one by one from Parts."
      : `Open the Checklist and install the next part (${done} of ${total} done).`;
  }
  if (state.details?.failed) return "The engine has failed: open Engine to repair or rebuild it.";
  const running = t !== undefined && (t.running || t.cranking);
  if (!running) return touch ? "Tap Start to fire up the engine." : "Press Start to fire up the engine.";
  if (touch) return controlOn ? "Slide the pedal up to rev. Hold LAUNCH for the two-step." : "Tap Pedal to take the throttle.";
  return "W to rev (Shift for half), 1–9 to hold, Space for launch control. Then try the Dyno.";
}

/** Label of the start button, whether it can be pressed and why not. */
export function startState(state: UiState, t: Snapshot | undefined): [string, boolean, string | undefined] {
  const running = t !== undefined && (t.running || t.cranking);
  if (running) {
    if (state.details?.dyno) return ["Stop", false, "Abort the dyno run to stop the engine."];
    return ["Stop", true, undefined];
  }
  const info = focusedBuild(state);
  if (!info) return ["Start", false, "No build selected."];
  if (state.details?.failed) return ["Start", false, "The engine has failed: repair or rebuild it."];
  if (!state.visiting() && state.jobs.current) return ["Start", false, "Wait for the installation work to finish."];
  const [ok, missing] = Compat.canStart(info.engine, info.build.installed);
  if (!ok) return ["Start", false, missing[0] ?? "The engine is not complete."];
  return ["Start", true, undefined];
}

interface Toast {
  el: HTMLElement;
  expires: number;
}

export class Hud {
  readonly el: HTMLDivElement;
  readonly topBarEl: HTMLDivElement;
  readonly visitorBar: HTMLDivElement;
  readonly hintEl: HTMLDivElement;
  readonly toastHost: HTMLDivElement;
  readonly gauges: HTMLDivElement;
  readonly modes: HTMLDivElement;
  readonly touch: HTMLDivElement;
  readonly pedal: HTMLDivElement;
  readonly launchButton: HTMLButtonElement;
  readonly buttons: { frame: HTMLButtonElement; start: HTMLButtonElement; control: HTMLButtonElement; views: Record<ViewMode, HTMLButtonElement> };
  private readonly ctx: Ctx;
  private readonly input: ThrottleInput;
  private readonly toasts: Toast[] = [];
  private refreshClock = 0;
  private compact = false;
  private sheetOpen = false;
  private clockTime = 0;
  private readonly top: { money: HTMLElement; build: HTMLElement; progress: HTMLElement; job: HTMLElement };
  private readonly gauge: {
    title: HTMLElement;
    status: HTMLElement;
    rpm: HTMLElement;
    rpmFill: HTMLElement;
    redZone: HTMLElement;
    throttleFill: HTMLElement;
    throttleValue: HTMLElement;
    boostRow: HTMLElement;
    boostFill: HTMLElement;
    boostValue: HTMLElement;
    readouts: Record<string, HTMLElement>;
    lights: HTMLElement;
  };
  private lightsKey = "";
  private pedalFill: HTMLElement;
  /** Signature of what the visitor bar shows ("-" forces the first update). */
  private visitorKey = "-";

  constructor(ctx: Ctx, input: ThrottleInput) {
    this.ctx = ctx;
    this.input = input;

    // Top bar.
    this.top = {
      money: h("span", { class: "top-money", name: "Money" }),
      build: h("span", { class: "top-build", name: "Build" }),
      progress: h("span", { class: "top-progress", name: "Progress" }),
      job: h("span", { class: "top-job", name: "Job" }),
    };
    this.topBarEl = h("div", { class: "hud-top", name: "TopBar", attrs: { role: "status" } }, this.top.money, this.top.build, this.top.progress, this.top.job);
    this.visitorBar = h("div", { class: "hud-visitor", name: "VisitorBar" });
    this.hintEl = h("div", { class: "hud-hint", name: "Hint" });
    this.toastHost = h("div", { class: "toasts", name: "Toasts", attrs: { "aria-live": "polite" } });

    // Gauges.
    const meter = (name: string, text: string, color: string): [HTMLElement, HTMLElement, HTMLElement] => {
      const fill = h("div", { class: "meter-fill", style: { background: color } });
      const value = h("span", { class: "meter-value mono" });
      const row = h("div", { class: "meter", name }, h("span", { class: "meter-label", text }), h("div", { class: "meter-track" }, fill), value);
      return [row, fill, value];
    };
    const [throttleRow, throttleFill, throttleValue] = meter("Throttle", "Throttle", colors.info);
    const [boostRow, boostFill, boostValue] = meter("Boost", "Boost", colors.boost);
    const readouts: Record<string, HTMLElement> = {};
    const grid = h("div", { class: "readouts" });
    for (const key of ["Power", "Torque", "Coolant", "Oil", "EGT", "Mixture"]) {
      readouts[key] = h("span", { class: "readout-value mono", text: "—" });
      grid.appendChild(h("div", { class: "readout", name: key }, h("span", { class: "readout-label", text: key.toUpperCase() }), readouts[key]));
    }
    const rpmFill = h("div", { class: "rpm-fill" });
    const redZone = h("div", { class: "rpm-red" });
    this.gauge = {
      title: h("span", { class: "gauge-title" }),
      status: h("span", { class: "gauge-status" }),
      rpm: h("span", { class: "rpm-value mono", text: "0" }),
      rpmFill,
      redZone,
      throttleFill,
      throttleValue,
      boostRow,
      boostFill,
      boostValue,
      readouts,
      lights: h("div", { class: "lights", name: "Lights" }),
    };
    this.gauges = h(
      "div",
      { class: "gauges hidden", name: "Gauges" },
      h("div", { class: "gauge-head" }, this.gauge.title, this.gauge.status),
      h("div", { class: "rpm-row" }, this.gauge.rpm, h("div", { class: "rpm-track" }, rpmFill, redZone)),
      throttleRow,
      boostRow,
      grid,
      this.gauge.lights,
    );

    // Mode buttons.
    const mode = (name: string, text: string, onClick: () => void, title?: string): HTMLButtonElement => button(text, onClick, "secondary", { name, class: "mode", title });
    const views = {} as Record<ViewMode, HTMLButtonElement>;
    const frame = mode("Frame", "Frame (G)", () => ctx.app.stage?.resetCamera(), "Show the whole engine");
    const start = mode("Start", "Start", () => {
      const t = ctx.state.telemetry();
      const running = t !== undefined && (t.running || t.cranking);
      ctx.request(running ? "StopEngine" : "StartEngine");
    });
    const control = mode("Control", "Pedal (F)", () => ctx.app.control.set(!ctx.app.control.on), "On-screen throttle pedal");
    for (const [key, text] of [
      ["exploded", "Exploded (X)"],
      ["cutaway", "Cutaway (C)"],
      ["slowMotion", "Slow-mo (Z)"],
    ] as [ViewMode, string][]) {
      views[key] = mode(`View_${key}`, text, () => ctx.app.stage?.toggleViewMode(key));
      if (!ctx.app.stage) setEnabled(views[key], false, "The 3D view is not available in this browser.");
    }
    if (!ctx.app.stage) setEnabled(frame, false, "The 3D view is not available in this browser.");
    this.buttons = { frame, start, control, views };
    this.modes = h("div", { class: "modes", name: "Modes" }, frame, start, control, views.exploded, views.cutaway, views.slowMotion);

    // Pedal and launch.
    this.pedalFill = h("div", { class: "pedal-fill" });
    this.pedal = h("div", { class: "pedal", name: "Pedal", attrs: { role: "slider", "aria-label": "Throttle pedal", "aria-valuemin": "0", "aria-valuemax": "100", tabindex: "0" } }, this.pedalFill, h("span", { class: "pedal-caption", text: "THROTTLE" }));
    trackDrag(this.pedal);
    const fromY = (y: number): void => {
      const rect = this.pedal.getBoundingClientRect();
      this.setPedal(pedalValue(y, rect.top, rect.height));
    };
    this.pedal.addEventListener("pointerdown", (e) => {
      e.preventDefault();
      this.pedal.setPointerCapture?.(e.pointerId);
      fromY(e.clientY);
    });
    this.pedal.addEventListener("pointermove", (e) => {
      if (this.pedal.hasPointerCapture?.(e.pointerId)) fromY(e.clientY);
    });
    const release = (): void => this.setPedal(0);
    this.pedal.addEventListener("pointerup", release);
    this.pedal.addEventListener("pointercancel", release);
    this.pedal.addEventListener("lostpointercapture", release);
    this.launchButton = h("button", { class: "launch", name: "Launch", text: "LAUNCH", attrs: { type: "button", "aria-label": "Launch control (hold)" } });
    const launchOn = (e: Event): void => {
      e.preventDefault();
      this.launchButton.classList.add("on");
      input.setLaunchButton(true);
    };
    const launchOff = (): void => {
      this.launchButton.classList.remove("on");
      input.setLaunchButton(false);
    };
    this.launchButton.addEventListener("pointerdown", (e) => {
      this.launchButton.setPointerCapture?.(e.pointerId);
      launchOn(e);
    });
    this.launchButton.addEventListener("pointerup", launchOff);
    this.launchButton.addEventListener("pointercancel", launchOff);
    this.launchButton.addEventListener("lostpointercapture", launchOff);
    this.touch = h("div", { class: "touch-controls hidden", name: "Touch" }, this.launchButton, this.pedal);

    this.el = h("div", { class: "hud", name: "Hud" }, this.topBarEl, this.visitorBar, this.hintEl, this.toastHost, this.gauges, this.modes, this.touch);
  }

  private setPedal(v: number): void {
    this.input.setPedal(v);
    this.pedalFill.style.height = `${v * 100}%`;
    this.pedal.setAttribute("aria-valuenow", String(Math.round(v * 100)));
  }

  /** Adds a toast; old ones go when more than MAX_TOASTS show. */
  toast(kind: string, text: string): void {
    const color = statusColor(kind);
    const el = h("div", { class: "toast", style: { "--toast": color }, attrs: { role: kind === "Error" || kind === "Failure" ? "alert" : "status" } }, h("span", { class: "toast-kind", text: kind === "Money" ? "+" : kind === "Error" || kind === "Failure" ? "!" : "•" }), h("span", { text }));
    el.addEventListener("click", () => {
      el.remove();
      const i = this.toasts.findIndex((t) => t.el === el);
      if (i >= 0) this.toasts.splice(i, 1);
    });
    this.toastHost.appendChild(el);
    const life = kind === "Error" || kind === "Failure" ? ERROR_TOAST_SECONDS : TOAST_SECONDS;
    this.toasts.push({ el, expires: this.clockTime + life });
    while (this.toasts.length > MAX_TOASTS) this.toasts.shift()?.el.remove();
  }

  toastCount(): number {
    return this.toasts.length;
  }

  layout(compact: boolean, sheetOpen: boolean): void {
    this.compact = compact;
    this.sheetOpen = sheetOpen;
    this.refreshClock = 0;
  }

  private covered(): boolean {
    return this.compact && this.sheetOpen;
  }

  private refreshVisitorBar(): void {
    const game = this.ctx.game;
    const visitor = game.visitor;
    const key = visitor ? `${visitor.build.id}|${visitor.build.name}|${game.focus}` : "";
    if (key === this.visitorKey) return;
    this.visitorKey = key;
    clear(this.visitorBar);
    this.visitorBar.classList.toggle("hidden", !visitor);
    this.el.classList.toggle("visiting", visitor !== undefined);
    if (!visitor) return;
    const engine = ENGINE_BY_ID[visitor.build.engineId];
    const looking = game.focus === "visitor";
    this.visitorBar.append(
      h("span", { class: "visitor-text", text: `${looking ? "Looking at" : "Visitor stand:"} ${visitor.build.name} · ${engine?.name ?? "?"}` }),
      button(looking ? "My stand" : "Visitor", () => this.ctx.request("Focus", { focus: looking ? "own" : "visitor" }), "primary", { name: "SwitchStand" }),
      button("Leave", () => this.ctx.request("LeaveVisitor"), "ghost", { name: "LeaveVisitor" }),
    );
  }

  /** Updates everything (every frame: the cheap parts; text and buttons every REFRESH). */
  step(dt: number): void {
    this.clockTime += dt;
    for (let i = this.toasts.length - 1; i >= 0; i--) {
      if (this.clockTime >= this.toasts[i].expires) {
        this.toasts[i].el.remove();
        this.toasts.splice(i, 1);
      }
    }
    const state = this.ctx.state;
    const units = this.ctx.units();
    const t = state.telemetry();
    const info = focusedBuild(state);
    this.refreshClock -= dt;
    const refresh = this.refreshClock <= 0;
    if (refresh) this.refreshClock = REFRESH;

    // Gauges for the engine on the stand while it turns.
    const turning = t !== undefined && (t.running || t.cranking || t.rpm > 30);
    const showGauges = turning && !this.covered();
    this.gauges.classList.toggle("hidden", !showGauges);
    // Lets the layout keep toasts clear of the gauges while they show.
    this.el.classList.toggle("gauges-on", showGauges);
    if (turning && t && info) {
      const engine = info.engine;
      const redline = engine.redline;
      const g = this.gauge;
      const scale = rpmScale(redline);
      g.rpm.textContent = String(Math.round(t.rpm / 10) * 10);
      g.rpmFill.style.width = `${Math.min(1, Math.max(0, t.rpm / scale)) * 100}%`;
      g.rpmFill.style.background = t.rpm >= redline ? colors.danger : colors.accent;
      g.redZone.style.left = `${(redline / scale) * 100}%`;
      g.redZone.style.width = `${(1 - redline / scale) * 100}%`;
      g.throttleFill.style.width = `${t.throttle * 100}%`;
      g.throttleValue.textContent = Fmt.percent(t.throttle);
      g.boostRow.classList.toggle("hidden", !t.turbos);
      if (t.turbos) {
        const boost = Math.max(0, t.map - Units.P_ATM);
        g.boostFill.style.width = `${Math.min(1, boost / boostScale(t.boostTarget, boost)) * 100}%`;
        g.boostValue.textContent = Fmt.boost(boost, units);
      }
      const hp = t.rpm > 0 ? Units.hpFromTorque(Math.max(t.torque, 0), t.rpm) : 0;
      g.readouts.Power.textContent = Fmt.powerShort(hp);
      g.readouts.Torque.textContent = Fmt.torque(t.torque, units);
      g.readouts.Coolant.textContent = Fmt.temp(t.coolant, units);
      g.readouts.Coolant.style.color = t.coolant > 108 ? colors.danger : "";
      g.readouts.Oil.textContent = Fmt.temp(t.oil, units);
      g.readouts.Oil.style.color = t.oil > 135 ? colors.danger : "";
      g.readouts.EGT.textContent = Fmt.temp(t.egt, units);
      g.readouts.EGT.style.color = t.egt > 950 ? colors.danger : "";
      g.readouts.Mixture.textContent = Fmt.lambdaShort(t.lambda);
      g.readouts.Mixture.title = Fmt.lambda(t.lambda, engine.fuel === "Diesel");
      const lights = indicators(t);
      const key = lights.map((l) => l.key).join(",");
      if (key !== this.lightsKey) {
        this.lightsKey = key;
        clear(g.lights);
        for (const light of lights) {
          const p = pill(light.text, light.color);
          p.dataset.name = `Light_${light.key}`;
          g.lights.appendChild(p);
        }
      }
      if (refresh) {
        const owner = state.visiting() ? "Visitor" : "Your engine";
        const dyno = state.focusedDyno();
        let status: string;
        let color: string;
        if (dyno?.active) {
          status = "DYNO · " + (PHASES[dyno.phase] ?? dyno.phase);
          color = colors.accent;
        } else if (t.cranking) {
          status = "CRANKING";
          color = colors.warn;
        } else {
          status = t.running ? "RUNNING" : "SPINNING DOWN";
          color = t.running ? colors.good : colors.muted;
        }
        g.title.textContent = `${owner}  ·  ${engine.name}`;
        g.status.textContent = status;
        g.status.style.color = color;
      }
    }

    if (!refresh) return;

    const bar = topBar(state);
    this.top.money.textContent = bar.money;
    this.top.build.textContent = bar.build;
    this.top.progress.textContent = bar.progress;
    this.top.progress.classList.toggle("hidden", bar.progress === "");
    this.top.job.textContent = bar.job;
    this.top.job.classList.toggle("hidden", bar.job === "");
    this.refreshVisitorBar();

    const controlOn = this.ctx.app.control.on;
    const text = state.settings().showHints ? hint(state, controlOn, this.ctx.touch, t) : undefined;
    this.hintEl.textContent = text ?? "";
    this.hintEl.classList.toggle("hidden", text === undefined || this.covered());

    const [label, enabled, reason] = startState(state, t);
    this.buttons.start.textContent = label;
    this.buttons.start.classList.toggle("btn-danger", label === "Stop");
    this.buttons.start.classList.toggle("btn-good", label === "Start" && enabled);
    setEnabled(this.buttons.start, enabled, reason);
    this.buttons.control.classList.toggle("on", controlOn);
    this.buttons.control.setAttribute("aria-pressed", controlOn ? "true" : "false");
    const modes = this.ctx.app.stage?.modes;
    for (const [key, b] of Object.entries(this.buttons.views) as [ViewMode, HTMLButtonElement][]) {
      const on = modes?.[key] === true;
      b.classList.toggle("on", on);
      b.setAttribute("aria-pressed", on ? "true" : "false");
    }
    this.modes.classList.toggle("hidden", this.covered());

    const showTouch = controlOn && !this.covered();
    if (!showTouch && !this.touch.classList.contains("hidden")) {
      this.setPedal(0);
      this.launchButton.classList.remove("on");
      this.input.setLaunchButton(false);
    }
    this.touch.classList.toggle("hidden", !showTouch);
    this.el.classList.toggle("pedal-on", showTouch);
  }
}
