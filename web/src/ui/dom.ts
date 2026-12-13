// A small widget kit on plain DOM elements (no framework): buttons that can
// be disabled with a reason, switches, sliders with -/+ steps, segmented
// choices, meters, stat rows, pills, cards and text boxes. Every control is
// a real <button>/<input> so it works with the keyboard and screen readers.

import { colors } from "./theme";

export type Child = Node | string | number | null | undefined | false;

export interface Props {
  class?: string;
  text?: string;
  title?: string;
  /** data-name, used by tests and for styling hooks. */
  name?: string;
  style?: Partial<Record<string, string>>;
  attrs?: Record<string, string>;
  on?: Partial<Record<string, (event: Event) => void>>;
}

function append(el: Element, children: (Child | Child[])[]): void {
  for (const child of children) {
    if (Array.isArray(child)) append(el, child);
    else if (child === null || child === undefined || child === false) continue;
    else if (typeof child === "string" || typeof child === "number") el.appendChild(document.createTextNode(String(child)));
    else el.appendChild(child);
  }
}

/** Creates an element with properties and children. */
export function h<K extends keyof HTMLElementTagNameMap>(
  tag: K,
  props?: Props | null,
  ...children: (Child | Child[])[]
): HTMLElementTagNameMap[K] {
  const el = document.createElement(tag);
  if (props) {
    if (props.class) el.className = props.class;
    if (props.text !== undefined) el.textContent = props.text;
    if (props.title) el.title = props.title;
    if (props.name) el.dataset.name = props.name;
    if (props.style) for (const [k, v] of Object.entries(props.style)) if (v !== undefined) el.style.setProperty(k, v);
    if (props.attrs) for (const [k, v] of Object.entries(props.attrs)) el.setAttribute(k, v);
    if (props.on) for (const [k, fn] of Object.entries(props.on)) if (fn) el.addEventListener(k, fn);
  }
  append(el, children);
  return el;
}

export function clear(el: Element): void {
  while (el.firstChild) el.removeChild(el.firstChild);
}

/** Rounds v to a multiple of step. */
export function snap(v: number, step: number): number {
  if (!(step > 0)) return v;
  const out = Math.round(v / step) * step;
  // Remove binary noise (0.1 + 0.2) so readouts and saved values stay clean.
  return Math.round(out * 1e6) / 1e6;
}

// ---------------------------------------------------------------------------
// Hooks set by the interface
// ---------------------------------------------------------------------------

export type UiSoundName = "click" | "hover" | "toggle" | "purchase" | "error" | "success" | "notify";

export const hooks = {
  /** Plays an interface sound. */
  sound: (_name: UiSoundName): void => {},
  /** Explains a press on a disabled control (a toast). */
  blocked: (_reason: string): void => {},
};

let lastHover = 0;
function hoverSound(event: Event): void {
  const pe = event as PointerEvent;
  if (pe.pointerType && pe.pointerType !== "mouse") return;
  const now = performance.now();
  if (now - lastHover < 70) return;
  lastHover = now;
  hooks.sound("hover");
}

// ---------------------------------------------------------------------------
// Drags (sliders, the pedal): the interface does not rebuild a panel while
// one is in progress.
// ---------------------------------------------------------------------------

let drags = 0;
export function isDragging(): boolean {
  return drags > 0;
}

/** Counts a drag from pointerdown until the pointer is released anywhere. */
export function trackDrag(el: HTMLElement): void {
  el.addEventListener("pointerdown", () => {
    drags += 1;
    let done = false;
    const end = (): void => {
      if (done) return;
      done = true;
      drags = Math.max(0, drags - 1);
      window.removeEventListener("pointerup", end, true);
      window.removeEventListener("pointercancel", end, true);
      window.removeEventListener("blur", end);
    };
    window.addEventListener("pointerup", end, true);
    window.addEventListener("pointercancel", end, true);
    window.addEventListener("blur", end);
  });
}

// ---------------------------------------------------------------------------
// Text
// ---------------------------------------------------------------------------

export function label(text: string, color?: string, cls = ""): HTMLDivElement {
  return h("div", { class: ("label " + cls).trim(), text, style: color ? { color } : undefined });
}

export function heading(text: string, cls = ""): HTMLDivElement {
  return h("div", { class: ("heading " + cls).trim(), text });
}

export function muted(text: string, cls = ""): HTMLDivElement {
  return h("div", { class: ("muted " + cls).trim(), text });
}

/** Small capitals section caption inside a card. */
export function caption(text: string, color?: string): HTMLDivElement {
  return h("div", { class: "caption", text, style: color ? { color } : undefined });
}

// ---------------------------------------------------------------------------
// Buttons
// ---------------------------------------------------------------------------

export type ButtonStyle = "primary" | "secondary" | "danger" | "good" | "ghost";

export interface ButtonOptions {
  name?: string;
  class?: string;
  title?: string;
}

/** A button; onClick runs unless it is disabled with setEnabled (then the reason is shown). */
export function button(
  text: string,
  onClick: () => void,
  style: ButtonStyle = "secondary",
  options: ButtonOptions = {},
): HTMLButtonElement {
  const el = h("button", {
    class: `btn btn-${style}${options.class ? " " + options.class : ""}`,
    text,
    name: options.name,
    title: options.title,
    attrs: { type: "button" },
  });
  el.addEventListener("pointerenter", (e) => {
    if (el.getAttribute("aria-disabled") !== "true") hoverSound(e);
  });
  el.addEventListener("click", (e) => {
    e.stopPropagation();
    if (el.getAttribute("aria-disabled") === "true") {
      hooks.sound("error");
      const reason = el.dataset.reason;
      if (reason) hooks.blocked(reason);
      return;
    }
    hooks.sound("click");
    onClick();
  });
  return el;
}

export function setEnabled(el: HTMLElement, enabled: boolean, reason?: string): void {
  el.setAttribute("aria-disabled", enabled ? "false" : "true");
  el.classList.toggle("disabled", !enabled);
  if (!enabled && reason) {
    el.dataset.reason = reason;
    el.title = reason;
  } else {
    delete el.dataset.reason;
    if (enabled) el.removeAttribute("title");
  }
}

export function isEnabled(el: HTMLElement): boolean {
  return el.getAttribute("aria-disabled") !== "true";
}

/** A row of buttons that wraps onto further lines. */
export function buttonRow(buttons: HTMLElement[]): HTMLDivElement {
  return h("div", { class: "button-row" }, buttons);
}

// ---------------------------------------------------------------------------
// Switch
// ---------------------------------------------------------------------------

export interface Toggle {
  el: HTMLDivElement;
  input: HTMLButtonElement;
  set(on: boolean): void;
  setEnabled(on: boolean, reason?: string): void;
}

/** A labelled on/off switch. */
export function toggle(text: string, value: boolean, onChange: (on: boolean) => void, name?: string): Toggle {
  const input = h("button", { class: "switch", attrs: { type: "button", role: "switch", "aria-label": text } }, h("span", { class: "knob" }));
  const el = h("div", { class: "toggle-row", name }, h("span", { class: "toggle-label", text }), input);
  let current = value;
  const set = (on: boolean): void => {
    current = on;
    input.setAttribute("aria-checked", on ? "true" : "false");
    input.classList.toggle("on", on);
  };
  set(value);
  input.addEventListener("click", (e) => {
    e.stopPropagation();
    if (input.getAttribute("aria-disabled") === "true") {
      hooks.sound("error");
      if (input.dataset.reason) hooks.blocked(input.dataset.reason);
      return;
    }
    hooks.sound("toggle");
    set(!current);
    onChange(current);
  });
  return { el, input, set, setEnabled: (on, reason) => setEnabled(input, on, reason) };
}

// ---------------------------------------------------------------------------
// Slider
// ---------------------------------------------------------------------------

export interface Slider {
  el: HTMLDivElement;
  range: HTMLInputElement;
  set(v: number): void;
  get(): number;
  setEnabled(on: boolean, reason?: string): void;
}

/**
 * A labelled slider with -/+ buttons (precise and touch friendly).
 * onChange(value, final): final is true when a drag or a step completes.
 */
export function slider(
  text: string,
  min: number,
  max: number,
  step: number,
  value: number,
  format: (v: number) => string,
  onChange: (v: number, final: boolean) => void,
  name?: string,
): Slider {
  const readout = h("span", { class: "slider-value" });
  const range = h("input", {
    class: "range",
    attrs: { type: "range", min: String(min), max: String(max), step: String(step), "aria-label": text },
  });
  trackDrag(range);
  let current = value;
  let enabled = true;
  let reason: string | undefined;
  const show = (): void => {
    range.value = String(current);
    readout.textContent = format(current);
    const f = max > min ? (current - min) / (max - min) : 0;
    range.style.setProperty("--fill", `${Math.max(0, Math.min(1, f)) * 100}%`);
  };
  const set = (v: number): void => {
    current = Math.min(max, Math.max(min, snap(v, step)));
    show();
  };
  const change = (v: number, final: boolean): void => {
    if (!enabled) return;
    const before = current;
    set(v);
    if (current !== before || final) onChange(current, final);
  };
  const stepButton = (sign: number): HTMLButtonElement => {
    const b = h("button", { class: "step", text: sign < 0 ? "−" : "+", attrs: { type: "button", "aria-label": `${sign < 0 ? "Decrease" : "Increase"} ${text}` } });
    b.addEventListener("click", (e) => {
      e.stopPropagation();
      if (!enabled) {
        hooks.sound("error");
        if (reason) hooks.blocked(reason);
        return;
      }
      hooks.sound("click");
      change(current + sign * step, true);
    });
    return b;
  };
  const minus = stepButton(-1);
  const plus = stepButton(1);
  range.addEventListener("input", () => change(Number(range.value), false));
  range.addEventListener("change", () => change(Number(range.value), true));
  const el = h(
    "div",
    { class: "slider", name },
    h("div", { class: "slider-head" }, h("span", { class: "slider-label", text }), readout),
    h("div", { class: "slider-body" }, minus, range, plus),
  );
  set(value);
  return {
    el,
    range,
    set,
    get: () => current,
    setEnabled: (on, why) => {
      enabled = on;
      reason = why;
      range.disabled = !on;
      el.classList.toggle("disabled", !on);
      setEnabled(minus, on, why);
      setEnabled(plus, on, why);
    },
  };
}

// ---------------------------------------------------------------------------
// Segmented choice
// ---------------------------------------------------------------------------

export interface Option<T> {
  value: T;
  text: string;
}

export interface Choice<T> {
  el: HTMLDivElement;
  set(v: T): void;
  buttons: Map<T, HTMLButtonElement>;
  setEnabled(on: boolean, reason?: string): void;
}

export function choice<T>(options: Option<T>[], value: T, onChange: (v: T) => void, name?: string): Choice<T> {
  const el = h("div", { class: "choice", name, attrs: { role: "radiogroup" } });
  const buttons = new Map<T, HTMLButtonElement>();
  let current = value;
  let enabled = true;
  let reason: string | undefined;
  const set = (v: T): void => {
    current = v;
    for (const [optionValue, b] of buttons) {
      const on = optionValue === v;
      b.classList.toggle("on", on);
      b.setAttribute("aria-checked", on ? "true" : "false");
    }
  };
  for (const option of options) {
    const b = h("button", { class: "choice-option", text: option.text, attrs: { type: "button", role: "radio" } });
    b.addEventListener("click", (e) => {
      e.stopPropagation();
      if (!enabled) {
        hooks.sound("error");
        if (reason) hooks.blocked(reason);
        return;
      }
      hooks.sound("toggle");
      if (current !== option.value) {
        set(option.value);
        onChange(option.value);
      }
    });
    buttons.set(option.value, b);
    el.appendChild(b);
  }
  set(value);
  return {
    el,
    set,
    buttons,
    setEnabled: (on, why) => {
      enabled = on;
      reason = why;
      el.classList.toggle("disabled", !on);
    },
  };
}

// ---------------------------------------------------------------------------
// Meters, stats, pills, cards
// ---------------------------------------------------------------------------

export interface Bar {
  el: HTMLDivElement;
  set(fraction: number, color?: string): void;
}

export function bar(fraction: number, color: string = colors.accent, height = 8, name?: string): Bar {
  const fill = h("div", { class: "bar-fill" });
  const el = h("div", { class: "bar", name, style: { height: `${height}px` }, attrs: { role: "meter", "aria-valuemin": "0", "aria-valuemax": "100" } }, fill);
  const set = (f: number, c?: string): void => {
    const v = Number.isFinite(f) ? Math.min(1, Math.max(0, f)) : 0;
    fill.style.width = `${v * 100}%`;
    if (c) fill.style.background = c;
    el.setAttribute("aria-valuenow", String(Math.round(v * 100)));
  };
  fill.style.background = color;
  set(fraction);
  return { el, set };
}

/** Label / value pair on one line. Returns the row; its value element is .stat-value. */
export function stat(name: string, value: string, color?: string): HTMLDivElement {
  return h(
    "div",
    { class: "stat" },
    h("span", { class: "stat-name", text: name }),
    h("span", { class: "stat-value", text: value, style: color ? { color } : undefined }),
  );
}

export function statValue(row: HTMLElement): HTMLElement {
  return row.querySelector(".stat-value") as HTMLElement;
}

export function pill(text: string, color: string): HTMLSpanElement {
  return h("span", { class: "pill", text, style: { color, "--pill": color } });
}

export function pills(...items: (HTMLElement | null | undefined | false)[]): HTMLDivElement {
  return h("div", { class: "pills" }, items);
}

export function card(props: Props | null, ...children: (Child | Child[])[]): HTMLDivElement {
  const el = h("div", props, ...children);
  el.classList.add("card");
  return el;
}

/** Single-line text input; onCommit(text) on Enter or when focus leaves with a changed value. */
export function textbox(text: string, placeholder: string, onCommit: (text: string) => void, name?: string, maxLength = 32): HTMLInputElement {
  const input = h("input", { class: "textbox", name, attrs: { type: "text", placeholder, maxlength: String(maxLength), spellcheck: "false", autocomplete: "off" } });
  input.value = text;
  let committed = text;
  const commit = (): void => {
    if (input.value === committed) return;
    committed = input.value;
    onCommit(input.value);
  };
  input.addEventListener("keydown", (e) => {
    e.stopPropagation();
    if (e.key === "Enter") {
      commit();
      input.blur();
    } else if (e.key === "Escape") {
      input.value = committed;
      input.blur();
    }
  });
  input.addEventListener("keyup", (e) => e.stopPropagation());
  input.addEventListener("blur", commit);
  return input;
}

/** A message shown in place of a panel's content. */
export function empty(text: string, action?: string, onAction?: () => void): HTMLDivElement {
  return card({ class: "empty" }, muted(text), action && onAction ? button(action, onAction, "primary") : null);
}
