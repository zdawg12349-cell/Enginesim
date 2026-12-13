// The page around the 3D view: a navigation rail (a bottom bar on small
// screens), one open panel at a time in a side sheet (a bottom sheet on small
// screens), the HUD and the keyboard shortcuts.
//
// Panels are built on first open and rebuilt when something they watch
// changes, at most every REFRESH_GAP seconds, and never in the middle of a
// drag or while the player is typing in one of their text boxes.

import type { Game, Response } from "../game/game";
import type { Stage } from "../view/stage";
import { type UiSoundName, button, h, hooks, isDragging } from "./dom";
import { Hud } from "./hud";
import type { ThrottleInput } from "./input";
import type { App, Ctx, Panel } from "./panel";
import * as Airflow from "./panels/airflow";
import * as Boards from "./panels/boards";
import * as Builds from "./panels/builds";
import * as Checklist from "./panels/checklist";
import * as Dyno from "./panels/dyno";
import * as EnginePanel from "./panels/engine";
import * as Engines from "./panels/engines";
import * as Jobs from "./panels/jobs";
import * as Paint from "./panels/paint";
import * as Parts from "./panels/parts";
import * as ProgressPanel from "./panels/progress";
import * as SettingsPanel from "./panels/settings";
import * as Tune from "./panels/tune";
import type { UiState } from "./state";

export interface Section {
  id: string;
  label: string;
  create(ctx: Ctx): Panel;
}

/** The interface sections, in menu order. */
export const SECTIONS: readonly Section[] = [
  { id: "builds", label: "Builds", create: Builds.create },
  { id: "engines", label: "Engines", create: Engines.create },
  { id: "checklist", label: "Checklist", create: Checklist.create },
  { id: "parts", label: "Parts", create: Parts.create },
  { id: "jobs", label: "Queue", create: Jobs.create },
  { id: "engine", label: "Engine", create: EnginePanel.create },
  { id: "tune", label: "Tune", create: Tune.create },
  { id: "dyno", label: "Dyno", create: Dyno.create },
  { id: "turbo", label: "Airflow", create: Airflow.create },
  { id: "paint", label: "Paint", create: Paint.create },
  { id: "boards", label: "Boards", create: Boards.create },
  { id: "progress", label: "Progress", create: ProgressPanel.create },
  { id: "settings", label: "Settings", create: SettingsPanel.create },
];

/** Seconds between rebuilds of the open panel. */
export const REFRESH_GAP = 0.15;
/** Seconds between nav badge updates. */
export const BADGE_GAP = 0.5;

/** Small screens get the bottom bar and bottom sheet. */
export function isCompact(width: number, height: number): boolean {
  return width < 900 || height < 540;
}

/** Whether a panel watching `watches` needs a rebuild for `dirty`. */
export function needsRefresh(watches: ReadonlySet<string>, dirty: ReadonlySet<string>): boolean {
  if (dirty.has("all")) return true;
  for (const key of dirty) if (watches.has(key)) return true;
  return false;
}

interface Box {
  left: number;
  top: number;
  right: number;
  bottom: number;
  width: number;
  height: number;
}

/**
 * Screen area covered from the left and from the bottom by the navigation
 * and the open sheet ([left, bottom] in CSS pixels). A bar along the bottom
 * covers from the bottom; a column down the left covers from the left.
 */
export function coveredInsets(nav: Box, sheet: Box | undefined, width: number, height: number): [number, number] {
  let left = 0;
  let bottom = 0;
  for (const box of sheet ? [nav, sheet] : [nav]) {
    if (box.width <= 0 || box.height <= 0) continue;
    const bar = box.width >= width * 0.9 && box.bottom >= height - 1 - bottom;
    const column = !bar && box.height >= height * 0.6 && box.left <= 1 + left;
    if (bar) bottom = Math.max(bottom, height - box.top);
    else if (column) left = Math.max(left, box.right);
  }
  return [left, bottom];
}

/** Shortcut keys (KeyboardEvent.code) and what they do. */
export const SHORTCUTS: Record<string, string> = {
  KeyG: "frame",
  KeyF: "pedal",
  KeyX: "exploded",
  KeyC: "cutaway",
  KeyZ: "slowMotion",
  Escape: "close",
};

/** Whether keyboard focus is in a text field (shortcuts and throttle keys are off). */
export function typing(target: EventTarget | null): boolean {
  if (!target || typeof HTMLElement === "undefined" || !(target instanceof HTMLElement)) return false;
  if (target.isContentEditable) return true;
  const tag = target.tagName;
  if (tag === "TEXTAREA" || tag === "SELECT") return true;
  if (tag !== "INPUT") return false;
  const type = (target as HTMLInputElement).type;
  return type !== "range" && type !== "checkbox" && type !== "radio" && type !== "button";
}

export interface InterfaceOptions {
  game: Game;
  state: UiState;
  input: ThrottleInput;
  stage?: Stage;
  /** Interface sounds and the audio status line (undefined: no audio). */
  audio?: {
    playUi(name: UiSoundName, volume?: number): void;
    statusText(): string;
    unlock(): void;
  };
  touch: boolean;
}

interface NavItem {
  button: HTMLButtonElement;
  badge: HTMLElement;
}

export class Interface {
  readonly el: HTMLDivElement;
  readonly hud: Hud;
  readonly ctx: Ctx;
  readonly app: App;
  readonly nav: HTMLElement;
  readonly sheet: HTMLElement;
  private readonly sheetTitle: HTMLElement;
  private readonly sheetBody: HTMLElement;
  private readonly panels = new Map<string, Panel>();
  private readonly navItems = new Map<string, NavItem>();
  private readonly options: InterfaceOptions;
  private current?: Panel;
  private dirty = new Set<string>();
  private sinceRefresh = 0;
  private badgeClock = 0;
  private compact = false;
  /** False until the first frame, when the page layout can be measured. */
  private laidOut = false;
  private readonly cleanup: (() => void)[] = [];

  constructor(options: InterfaceOptions) {
    this.options = options;
    const { game, state, stage, input } = options;
    const control = {
      on: options.touch,
      set: (on: boolean): void => {
        control.on = on;
        if (!on) input.release();
      },
    };
    this.app = {
      stage,
      control,
      audioStatus: () => options.audio?.statusText() ?? "Audio is not available in this browser.",
      unlockAudio: () => options.audio?.unlock(),
    };

    this.ctx = {
      game,
      state,
      app: this.app,
      request: (action: string, payload?: Record<string, unknown>): Response => {
        const response = game.request(action, payload ?? {});
        if (!response.ok && response.reason) game.notify("Error", response.reason);
        return response;
      },
      open: (id: string, args?: unknown) => this.open(id, args),
      close: () => this.close(),
      sound: (name: UiSoundName) => this.sound(name),
      units: () => state.units(),
      touch: options.touch,
    };

    this.hud = new Hud(this.ctx, input);

    // Navigation.
    this.nav = h("nav", { class: "nav", name: "Nav", attrs: { "aria-label": "Sections" } });
    for (const section of SECTIONS) {
      const badge = h("span", { class: "badge hidden" });
      const b = h(
        "button",
        {
          class: "nav-item",
          name: `Nav_${section.id}`,
          attrs: { type: "button", "aria-pressed": "false", title: section.label },
          on: {
            click: () => {
              this.sound("click");
              if (this.current?.id === section.id) this.close();
              else this.open(section.id);
            },
          },
        },
        h("span", { class: "nav-label", text: section.label }),
        badge,
      );
      this.navItems.set(section.id, { button: b, badge });
      this.nav.appendChild(b);
    }

    // Sheet.
    this.sheetTitle = h("h2", { class: "sheet-title", name: "SheetTitle" });
    this.sheetBody = h("div", { class: "sheet-body", name: "SheetBody" });
    const closeButton = button("✕", () => this.close(), "ghost", { name: "CloseSheet", class: "sheet-close", title: "Close (Esc)" });
    closeButton.setAttribute("aria-label", "Close panel");
    this.sheet = h(
      "aside",
      { class: "sheet hidden", name: "Sheet", attrs: { "aria-labelledby": "sheet-title" } },
      h("div", { class: "sheet-head" }, h("div", { class: "sheet-grip", attrs: { "aria-hidden": "true" } }), this.sheetTitle, closeButton),
      this.sheetBody,
    );
    this.sheetTitle.id = "sheet-title";

    this.el = h("div", { class: "ui", name: "Interface" }, this.hud.el, this.sheet, this.nav);

    // Hooks: widget sounds and explanations for disabled controls.
    hooks.sound = (name) => this.sound(name);
    hooks.blocked = (reason) => this.hud.toast("Info", reason);

    this.cleanup.push(
      game.on("note", (note) => this.hud.toast(note.kind, note.text)),
      state.onDirty((keys) => {
        for (const key of keys) this.dirty.add(key);
      }),
    );
    if (stage) {
      this.cleanup.push(
        stage.onPick((slot) => {
          if (slot) this.open("parts", { slot });
        }),
      );
    }
    for (const note of game.loadNotes) this.hud.toast(note.kind, note.text);

    window.addEventListener("keydown", this.onKey);
    window.addEventListener("resize", this.onResize);
    this.onResize();
  }

  private sound(name: UiSoundName): void {
    if (name === "hover" && this.options.touch) return;
    this.options.audio?.playUi(name, name === "hover" ? 0.25 : 0.6);
  }

  private onResize = (): void => {
    const compact = isCompact(window.innerWidth, window.innerHeight);
    if (compact !== this.compact) {
      this.compact = compact;
      this.el.classList.toggle("compact", compact);
      document.body.classList.toggle("compact", compact);
    }
    this.hud.layout(this.compact, this.current !== undefined);
    this.updateInsets(true);
  };

  /** Tells the 3D view which part of the screen the menu and the open panel cover. */
  private updateInsets(instant = false): void {
    const stage = this.options.stage;
    if (!stage) return;
    const [left, bottom] = coveredInsets(this.nav.getBoundingClientRect(), this.current ? this.sheet.getBoundingClientRect() : undefined, window.innerWidth, window.innerHeight);
    stage.setInsets(left, bottom, instant);
  }

  private onKey = (e: KeyboardEvent): void => {
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    const action = SHORTCUTS[e.code];
    if (!action) return;
    if (action === "close") {
      if (this.current && !typing(e.target)) {
        e.preventDefault();
        this.close();
      }
      return;
    }
    if (typing(e.target) || e.repeat) return;
    const stage = this.options.stage;
    switch (action) {
      case "frame":
        stage?.resetCamera();
        break;
      case "pedal":
        this.app.control.set(!this.app.control.on);
        this.sound("toggle");
        break;
      case "exploded":
      case "cutaway":
      case "slowMotion":
        if (stage) {
          stage.toggleViewMode(action);
          this.sound("toggle");
        }
        break;
    }
  };

  /** The open panel's id (undefined when none is open). */
  openId(): string | undefined {
    return this.current?.id;
  }

  panel(id: string): Panel | undefined {
    return this.panels.get(id);
  }

  open(id: string, args?: unknown): void {
    const section = SECTIONS.find((s) => s.id === id);
    if (!section) return;
    let panel = this.panels.get(id);
    if (!panel) {
      panel = section.create(this.ctx);
      this.panels.set(id, panel);
    }
    if (this.current !== panel) {
      if (this.current) {
        this.current.closed?.();
        this.current.el.remove();
      }
      this.current = panel;
      this.sheetBody.appendChild(panel.el);
      this.sheetTitle.textContent = panel.title;
      this.sheet.dataset.panel = id;
      for (const [key, item] of this.navItems) {
        const on = key === id;
        item.button.classList.toggle("on", on);
        item.button.setAttribute("aria-pressed", on ? "true" : "false");
      }
    }
    panel.refresh();
    panel.opened?.(args);
    this.sinceRefresh = 0;
    this.sheet.classList.remove("hidden");
    this.el.classList.add("sheet-open");
    this.hud.layout(this.compact, true);
    this.updateInsets();
    // Bring the chosen nav item into view (the bottom bar scrolls).
    const nav = this.navItems.get(id);
    if (nav && this.compact) nav.button.scrollIntoView?.({ block: "nearest", inline: "nearest" });
  }

  close(): void {
    const panel = this.current;
    if (!panel) return;
    panel.closed?.();
    panel.el.remove();
    this.current = undefined;
    this.sheet.classList.add("hidden");
    this.el.classList.remove("sheet-open");
    delete this.sheet.dataset.panel;
    this.updateInsets();
    for (const item of this.navItems.values()) {
      item.button.classList.remove("on");
      item.button.setAttribute("aria-pressed", "false");
    }
    this.hud.layout(this.compact, false);
  }

  /** Rebuilds the open panel now, keeping its scroll position. */
  private refreshCurrent(): void {
    const panel = this.current;
    if (!panel) return;
    const scroller = panel.el.querySelector<HTMLElement>(".panel-body") ?? panel.el;
    const top = scroller.scrollTop;
    panel.refresh();
    const after = panel.el.querySelector<HTMLElement>(".panel-body") ?? panel.el;
    after.scrollTop = top;
  }

  /** Whether a rebuild now would disturb the player (dragging, typing in the panel). */
  private busy(): boolean {
    if (isDragging()) return true;
    const active = document.activeElement;
    return active instanceof HTMLElement && this.current !== undefined && this.current.el.contains(active) && typing(active);
  }

  private updateBadges(): void {
    const state = this.options.state;
    // Settings > Reduced motion also stills the interface's own animations.
    this.el.classList.toggle("reduced-motion", state.settings().reducedMotion === true);
    const set = (id: string, text: string | undefined, kind = ""): void => {
      const item = this.navItems.get(id);
      if (!item) return;
      item.badge.textContent = text ?? "";
      item.badge.className = `badge${text === undefined ? " hidden" : ""}${kind ? ` badge-${kind}` : ""}`;
    };
    const jobs = state.jobs;
    const count = (jobs.current ? 1 : 0) + jobs.queued.length;
    set("jobs", count > 0 ? String(count) : undefined);
    const claim = ProgressPanel.claimable(state.profile, state.now());
    set("progress", claim > 0 ? String(claim) : undefined, "good");
    const details = state.details;
    const warn = details !== undefined && (details.failed || details.warnings.length > 0);
    set("engine", warn ? "!" : undefined, details?.failed ? "danger" : "warn");
  }

  step(dt: number): void {
    if (!this.laidOut) {
      this.laidOut = true;
      this.onResize();
    }
    this.hud.step(dt);
    this.sinceRefresh += dt;
    const panel = this.current;
    if (panel && this.dirty.size > 0 && this.sinceRefresh >= REFRESH_GAP) {
      if (needsRefresh(panel.watches, this.dirty)) {
        if (!this.busy()) {
          this.refreshCurrent();
          this.dirty.clear();
          this.sinceRefresh = 0;
        }
      } else {
        this.dirty.clear();
      }
    } else if (!panel) {
      this.dirty.clear();
    }
    panel?.step?.(dt);
    this.badgeClock -= dt;
    if (this.badgeClock <= 0) {
      this.badgeClock = BADGE_GAP;
      this.updateBadges();
    }
  }

  dispose(): void {
    this.close();
    for (const off of this.cleanup) off();
    window.removeEventListener("keydown", this.onKey);
    window.removeEventListener("resize", this.onResize);
    hooks.sound = () => {};
    hooks.blocked = () => {};
    this.el.remove();
  }
}
