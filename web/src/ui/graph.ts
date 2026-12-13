// Line graph on a canvas (dyno power / torque curves). Series use a left or
// right axis. Redraws when its size changes and is sharp on HiDPI screens.

import { h } from "./dom";
import { colors } from "./theme";

export interface Series {
  /** [x, y] points. */
  points: [number, number][];
  color: string;
  axis?: "left" | "right";
  thickness?: number;
  /** 0..1 */
  alpha?: number;
  dashed?: boolean;
}

/** Rounded ticks covering [min, max] with about `count` steps. */
export function ticks(min: number, max: number, count: number): number[] {
  if (!(max > min)) return [min];
  const raw = (max - min) / Math.max(count, 1);
  const magnitude = 10 ** Math.floor(Math.log10(raw));
  let step = magnitude;
  for (const m of [1, 2, 2.5, 5, 10]) {
    if (m * magnitude >= raw) {
      step = m * magnitude;
      break;
    }
  }
  const out: number[] = [];
  for (let v = Math.ceil(min / step - 1e-9) * step; v <= max + 1e-9; v += step) out.push(Math.round(v * 1e6) / 1e6 + 0); // + 0 turns -0 into 0
  return out;
}

/** A "nice" upper bound for a data maximum (at least 5 % headroom). */
export function niceMax(value: number): number {
  if (!(value > 0)) return 1;
  const magnitude = 10 ** Math.floor(Math.log10(value));
  for (const m of [1, 1.2, 1.5, 2, 2.5, 3, 4, 5, 6, 8, 10]) {
    if (m * magnitude >= value * 1.05) return m * magnitude;
  }
  return 10 * magnitude;
}

const PAD = { left: 46, right: 46, top: 18, bottom: 26 };

/** Axis label for a tick value (whole numbers, one decimal for small steps). */
export function tickLabel(value: number): string {
  if (Math.abs(value) >= 1000) return `${(value / 1000).toFixed(1)}k`;
  return Number.isInteger(value) ? String(value) : value.toFixed(1);
}

export class Graph {
  readonly el: HTMLDivElement;
  readonly canvas: HTMLCanvasElement;
  series: Series[] = [];
  xRange: [number, number] = [0, 1];
  leftMax = 1;
  rightMax = 0;
  xLabel = "";
  /** Shown in the middle of the plot while there are no points. */
  emptyText = "";
  leftLabel = "";
  rightLabel = "";
  /** Line segments drawn on the last redraw (tests). */
  segments = 0;
  private observer?: ResizeObserver;

  constructor(height = 230, xLabel = "") {
    this.canvas = h("canvas", { class: "graph-canvas", attrs: { role: "img", "aria-label": "Dyno graph" } });
    this.el = h("div", { class: "graph", style: { height: `${height}px` } }, this.canvas);
    this.xLabel = xLabel;
    if (typeof ResizeObserver !== "undefined") {
      this.observer = new ResizeObserver(() => this.redraw());
      this.observer.observe(this.el);
    }
  }

  setLabels(xLabel: string, leftLabel: string, rightLabel: string): void {
    this.xLabel = xLabel;
    this.leftLabel = leftLabel;
    this.rightLabel = rightLabel;
  }

  /** Replaces the curves; the caller chooses the x range and the axis maxima. */
  set(series: Series[], xRange: [number, number], leftMax: number, rightMax = 0): void {
    this.series = series;
    this.xRange = xRange;
    this.leftMax = Math.max(leftMax, 1e-6);
    this.rightMax = rightMax;
    this.canvas.setAttribute("aria-label", `Graph of ${this.leftLabel}${this.rightLabel ? " and " + this.rightLabel : ""} against ${this.xLabel}`);
    this.redraw();
  }

  redraw(): void {
    const width = Math.max(1, this.el.clientWidth || 380);
    const height = Math.max(1, this.el.clientHeight || 230);
    const ratio = Math.min(2, typeof window !== "undefined" ? window.devicePixelRatio || 1 : 1);
    if (this.canvas.width !== Math.round(width * ratio) || this.canvas.height !== Math.round(height * ratio)) {
      this.canvas.width = Math.round(width * ratio);
      this.canvas.height = Math.round(height * ratio);
    }
    const g = this.canvas.getContext("2d");
    if (!g) return;
    g.setTransform(ratio, 0, 0, ratio, 0, 0);
    g.clearRect(0, 0, width, height);
    g.fillStyle = colors.background;
    g.fillRect(0, 0, width, height);
    const plotW = Math.max(1, width - PAD.left - PAD.right);
    const plotH = Math.max(1, height - PAD.top - PAD.bottom);
    const [x0, x1] = this.xRange;
    const xSpan = Math.max(x1 - x0, 1e-9);
    const px = (x: number): number => PAD.left + ((x - x0) / xSpan) * plotW;
    const py = (y: number, max: number): number => PAD.top + (1 - Math.min(1, Math.max(0, y / max))) * plotH;

    g.font = "11px system-ui, sans-serif";
    g.lineWidth = 1;
    g.strokeStyle = "rgba(56, 62, 74, 0.55)";
    g.textBaseline = "middle";
    // Vertical grid + RPM labels.
    g.textAlign = "center";
    g.fillStyle = colors.muted;
    for (const tick of ticks(x0, x1, 6)) {
      const x = Math.round(px(tick)) + 0.5;
      g.beginPath();
      g.moveTo(x, PAD.top);
      g.lineTo(x, PAD.top + plotH);
      g.stroke();
      g.fillText(tickLabel(tick), x, height - 10);
    }
    // Horizontal grid + left axis.
    g.textAlign = "right";
    g.fillStyle = colors.power;
    for (const tick of ticks(0, this.leftMax, 4)) {
      const y = Math.round(py(tick, this.leftMax)) + 0.5;
      g.beginPath();
      g.moveTo(PAD.left, y);
      g.lineTo(PAD.left + plotW, y);
      g.stroke();
      g.fillText(tickLabel(tick), PAD.left - 6, y);
    }
    if (this.rightMax > 0) {
      g.textAlign = "left";
      g.fillStyle = colors.torque;
      for (const tick of ticks(0, this.rightMax, 4)) g.fillText(tickLabel(tick), PAD.left + plotW + 6, py(tick, this.rightMax));
    }
    g.textBaseline = "top";
    g.textAlign = "left";
    g.fillStyle = colors.power;
    g.fillText(this.leftLabel, 4, 2);
    g.textAlign = "right";
    g.fillStyle = colors.torque;
    g.fillText(this.rightLabel, width - 4, 2);
    g.textAlign = "center";
    g.fillStyle = colors.faint;
    g.fillText(this.xLabel, PAD.left + plotW / 2, 2);

    // Curves.
    let count = 0;
    g.lineJoin = "round";
    g.lineCap = "round";
    for (const s of this.series) {
      const max = s.axis === "right" ? this.rightMax : this.leftMax;
      if (!(max > 0) || s.points.length === 0) continue;
      g.save();
      g.globalAlpha = s.alpha ?? 1;
      g.strokeStyle = s.color;
      g.lineWidth = s.thickness ?? 2;
      if (s.dashed) g.setLineDash([6, 4]);
      g.beginPath();
      s.points.forEach(([x, y], i) => {
        if (i === 0) g.moveTo(px(x), py(y, max));
        else {
          g.lineTo(px(x), py(y, max));
          count += 1;
        }
      });
      g.stroke();
      g.restore();
    }
    this.segments = count;
    if (count === 0 && this.emptyText) {
      g.textAlign = "center";
      g.textBaseline = "middle";
      g.fillStyle = colors.muted;
      g.font = "13px system-ui, sans-serif";
      g.fillText(this.emptyText, PAD.left + plotW / 2, PAD.top + plotH / 2);
    }
  }

  dispose(): void {
    this.observer?.disconnect();
  }
}
