// Visual constants of the interface: a dark workshop palette with an orange
// accent, status colours and the health scale. The same values are CSS
// custom properties in styles.css; these copies are for canvases (graphs,
// the airflow diagram, the map editor) and inline status colours.

export const colors = {
  background: "#101216",
  panel: "#181b21",
  raised: "#21252d",
  hover: "#2b303a",
  stroke: "#383e4a",
  text: "#eaecf0",
  muted: "#969da8",
  faint: "#626975",
  accent: "#ff8a1f",
  accentDark: "#b85c0c",
  good: "#3ccf7a",
  warn: "#f2b233",
  danger: "#ef4d4d",
  info: "#4da3ff",
  torque: "#4da3ff",
  power: "#ff8a1f",
  boost: "#a078ff",
  previous: "#787e88",
} as const;

export type ColorName = keyof typeof colors;

const STATUS: Record<string, string> = {
  Installed: colors.good,
  Ready: colors.info,
  Blocked: colors.faint,
  Missing: colors.warn,
  NotRequired: colors.faint,
  Incompatible: colors.danger,
  Danger: colors.danger,
  Warning: colors.warn,
  Info: colors.info,
  Error: colors.danger,
  Money: colors.good,
  Purchase: colors.good,
  Achievement: colors.accent,
  Challenge: colors.accent,
  Failure: colors.danger,
  Build: colors.info,
  Repair: colors.good,
};

export function statusColor(status: string | undefined): string {
  return (status !== undefined && Object.prototype.hasOwnProperty.call(STATUS, status) && STATUS[status]) || colors.muted;
}

/** Green -> amber -> red for a 0..1 health value. */
export function healthColor(health: number): string {
  if (health >= 0.7) return colors.good;
  if (health >= 0.35) return colors.warn;
  return colors.danger;
}

/** "#rrggbb" -> [r, g, b] in 0..255. */
export function hexRgb(hex: string): [number, number, number] {
  const n = parseInt(hex.slice(1), 16);
  return [(n >> 16) & 255, (n >> 8) & 255, n & 255];
}

/** Linear blend of two "#rrggbb" colours by f in [0, 1], as a CSS rgb() string. */
export function blend(a: string, b: string, f: number): string {
  const t = Math.min(1, Math.max(0, Number.isFinite(f) ? f : 0));
  const ca = hexRgb(a);
  const cb = hexRgb(b);
  const mix = ca.map((v, i) => Math.round(v + (cb[i] - v) * t));
  return `rgb(${mix[0]}, ${mix[1]}, ${mix[2]})`;
}

/** [r, g, b] 0..255 as "#rrggbb". */
export function rgbHex(rgb: readonly number[]): string {
  return "#" + rgb.slice(0, 3).map((v) => Math.max(0, Math.min(255, Math.round(v))).toString(16).padStart(2, "0")).join("");
}
