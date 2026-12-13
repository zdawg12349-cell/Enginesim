// Grid editor for ECU tables: ignition and mixture maps by RPM x load, and
// one-row tables such as boost by RPM. Select cells (click, or drag across
// several), nudge them by fine or coarse steps, and see the live operating
// point and the cells the tune advisor flags. Rows and columns are 0-based;
// row 0 (lowest load) is drawn at the bottom.

import { button, buttonRow, h, hooks, setEnabled } from "./dom";

export interface MapOptions {
  rows: number;
  cols: number;
  rowLabels: string[];
  colLabels: string[];
  get(row: number, col: number): number;
  min: number;
  max: number;
  fine: number;
  coarse: number;
  format(v: number): string;
  color(v: number): string;
  /** Called with [row, col, value] of the changed cells. */
  apply(cells: [number, number, number][]): void;
  enabled?: boolean;
  lockedReason?: string;
  /** Selected cells ("row,col" keys). Pass a set the caller keeps so the selection survives a rebuild. */
  selection?: Set<string>;
}

/** Fractional index of `value` on an ascending axis (0..n-1). */
export function locate(axis: readonly number[], value: number): number {
  const n = axis.length;
  if (n === 0) return 0;
  if (!(value > axis[0])) return 0;
  if (value >= axis[n - 1]) return n - 1;
  for (let i = 0; i < n - 1; i++) {
    if (value <= axis[i + 1]) return i + (value - axis[i]) / Math.max(axis[i + 1] - axis[i], 1e-9);
  }
  return n - 1;
}

/**
 * New values of the selected cells after adding delta: clamped, rounded to
 * half the fine step and to 3 decimals. Unchanged cells are skipped.
 */
export function adjust(
  get: (row: number, col: number) => number,
  selection: ReadonlySet<string>,
  delta: number,
  min: number,
  max: number,
  step: number,
): [number, number, number][] {
  const out: [number, number, number][] = [];
  const half = step / 2;
  for (const key of [...selection].sort()) {
    const m = /^(\d+),(\d+)$/.exec(key);
    if (!m) continue;
    const row = Number(m[1]);
    const col = Number(m[2]);
    const old = get(row, col);
    let value = half > 0 ? Math.round((old + delta) / half) * half : old + delta;
    value = Math.min(max, Math.max(min, value));
    value = Math.round(value * 1000) / 1000;
    if (Math.abs(value - old) > 1e-9) out.push([row, col, value]);
  }
  return out;
}

// One drag across cells at a time, ended by any pointer release.
let dragMode: boolean | undefined;
let dragEndInstalled = false;
function installDragEnd(): void {
  if (dragEndInstalled || typeof window === "undefined") return;
  dragEndInstalled = true;
  const end = (): void => {
    dragMode = undefined;
  };
  window.addEventListener("pointerup", end);
  window.addEventListener("pointercancel", end);
  window.addEventListener("blur", end);
}

export class MapEditor {
  readonly el: HTMLDivElement;
  readonly selection: Set<string>;
  readonly cells = new Map<string, HTMLButtonElement>();
  private readonly flagged = new Set<string>();
  private readonly options: MapOptions;
  private readonly grid: HTMLDivElement;
  private readonly marker: HTMLDivElement;
  private readonly enabled: boolean;

  constructor(options: MapOptions) {
    this.options = options;
    const { rows, cols } = options;
    this.enabled = options.enabled !== false;
    this.selection = options.selection ?? new Set();
    // Drop keys outside this map's size.
    for (const key of [...this.selection]) {
      const m = /^(\d+),(\d+)$/.exec(key);
      if (!m || Number(m[1]) >= rows || Number(m[2]) >= cols) this.selection.delete(key);
    }
    this.grid = h("div", {
      class: "map-grid" + (rows === 1 ? " single" : ""),
      style: { "grid-template-columns": `34px repeat(${cols}, minmax(0, 1fr))` },
      attrs: { role: "grid", "aria-label": "Tune table" },
    });
    this.marker = h("div", { class: "map-marker", attrs: { "aria-hidden": "true" } });
    installDragEnd();
    for (let r = rows - 1; r >= 0; r--) {
      this.grid.appendChild(h("div", { class: "map-label row", text: options.rowLabels[r] ?? "" }));
      for (let c = 0; c < cols; c++) {
        const key = `${r},${c}`;
        const cell = h("button", { class: "map-cell", name: `Cell_${key}`, attrs: { type: "button", role: "gridcell" } });
        cell.addEventListener("pointerdown", (e) => {
          if (!this.enabled) return;
          e.preventDefault();
          dragMode = !this.selection.has(key);
          this.toggle(key, dragMode);
          hooks.sound("click");
          cell.releasePointerCapture?.(e.pointerId);
        });
        cell.addEventListener("pointerenter", () => {
          if (dragMode !== undefined && this.enabled) this.toggle(key, dragMode);
        });
        cell.addEventListener("keydown", (e) => {
          if (e.key === "Enter" || e.key === " ") {
            e.preventDefault();
            if (this.enabled) this.toggle(key, !this.selection.has(key));
          } else if (e.key === "+" || e.key === "=") {
            e.preventDefault();
            this.nudge(e.shiftKey ? options.coarse : options.fine);
          } else if (e.key === "-" || e.key === "_") {
            e.preventDefault();
            this.nudge(-(e.shiftKey ? options.coarse : options.fine));
          }
          e.stopPropagation();
        });
        this.cells.set(key, cell);
        this.grid.appendChild(cell);
      }
    }
    this.grid.appendChild(h("div", { class: "map-label" }));
    for (let c = 0; c < cols; c++) this.grid.appendChild(h("div", { class: "map-label col", text: options.colLabels[c] ?? "" }));
    const wrap = h("div", { class: "map-wrap" }, this.grid, this.marker);

    const nudgeButton = (text: string, delta: number, name: string): HTMLButtonElement =>
      button(text, () => this.nudge(delta), "secondary", { name });
    const tools = [
      button("All", () => this.select(() => true), "ghost", { name: "SelectAll" }),
      button("Clear", () => this.select(() => false), "ghost", { name: "SelectNone" }),
      nudgeButton("−" + options.format(options.coarse), -options.coarse, "CoarseDown"),
      nudgeButton("−" + options.format(options.fine), -options.fine, "FineDown"),
      nudgeButton("+" + options.format(options.fine), options.fine, "FineUp"),
      nudgeButton("+" + options.format(options.coarse), options.coarse, "CoarseUp"),
    ];
    if (!this.enabled) for (const b of tools) setEnabled(b, false, options.lockedReason ?? "Locked");
    this.el = h("div", { class: "map-editor" + (this.enabled ? "" : " locked") }, wrap, buttonRow(tools));
    this.paintAll();
  }

  private toggle(key: string, on: boolean): void {
    if (on) this.selection.add(key);
    else this.selection.delete(key);
    this.paint(key);
  }

  private paint(key: string): void {
    const cell = this.cells.get(key);
    if (!cell) return;
    const [r, c] = key.split(",").map(Number);
    const value = this.options.get(r, c);
    cell.textContent = this.options.format(value);
    cell.style.background = this.options.color(value);
    const selected = this.selection.has(key);
    cell.classList.toggle("selected", selected);
    cell.classList.toggle("flagged", this.flagged.has(key) && !selected);
    cell.setAttribute("aria-selected", selected ? "true" : "false");
    cell.setAttribute("aria-label", `Load ${this.options.rowLabels[r] ?? r}, ${this.options.colLabels[c] ?? c}: ${cell.textContent}`);
  }

  paintAll(): void {
    for (const key of this.cells.keys()) this.paint(key);
  }

  select(predicate: (row: number, col: number) => boolean): void {
    this.selection.clear();
    for (let r = 0; r < this.options.rows; r++) for (let c = 0; c < this.options.cols; c++) if (predicate(r, c)) this.selection.add(`${r},${c}`);
    this.paintAll();
  }

  setFlagged(list: readonly (readonly [number, number])[] | undefined): void {
    this.flagged.clear();
    for (const [r, c] of list ?? []) this.flagged.add(`${r},${c}`);
    this.paintAll();
  }

  /** Live operating point as fractional (row, col); undefined hides it. */
  setMarker(row: number | undefined, col: number | undefined): void {
    if (row === undefined || col === undefined) {
      this.marker.style.display = "none";
      return;
    }
    const first = this.cells.get(`${this.options.rows - 1},0`);
    const last = this.cells.get(`0,${this.options.cols - 1}`);
    if (!first || !last) return;
    const left = first.offsetLeft;
    const top = first.offsetTop;
    const cellW = (last.offsetLeft + last.offsetWidth - left) / this.options.cols;
    const cellH = (last.offsetTop + last.offsetHeight - top) / this.options.rows;
    this.marker.style.display = "block";
    this.marker.style.left = `${left + (col + 0.5) * cellW}px`;
    this.marker.style.top = `${top + (this.options.rows - 1 - row + 0.5) * cellH}px`;
  }

  nudge(delta: number): void {
    if (!this.enabled) return;
    const o = this.options;
    const changed = adjust(o.get, this.selection, delta, o.min, o.max, o.fine);
    if (changed.length > 0) o.apply(changed);
    else if (this.selection.size === 0) hooks.blocked("Select cells first: click or drag across the table.");
  }
}
