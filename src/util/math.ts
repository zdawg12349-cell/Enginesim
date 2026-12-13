// Numeric helpers shared by the simulation, audio, animation and UI.

export function clamp(x: number, lo: number, hi: number): number {
  if (x < lo) return lo;
  if (x > hi) return hi;
  return x;
}

export function lerp(a: number, b: number, t: number): number {
  return a + (b - a) * t;
}

export function invLerp(a: number, b: number, x: number): number {
  if (a === b) return 0;
  return (x - a) / (b - a);
}

/** Linear remap with clamping to the output range. */
export function remap(x: number, inA: number, inB: number, outA: number, outB: number): number {
  const t = clamp(invLerp(inA, inB, x), 0, 1);
  return outA + (outB - outA) * t;
}

export function smoothstep(edge0: number, edge1: number, x: number): number {
  const t = clamp((x - edge0) / (edge1 - edge0), 0, 1);
  return t * t * (3 - 2 * t);
}

/** Frame-rate independent exponential approach toward `target` with time constant `tau`. */
export function expApproach(current: number, target: number, tau: number, dt: number): number {
  if (tau <= 0) return target;
  return target + (current - target) * Math.exp(-dt / tau);
}

/** Move `current` toward `target` by at most `maxDelta`. */
export function moveToward(current: number, target: number, maxDelta: number): number {
  const delta = target - current;
  if (Math.abs(delta) <= maxDelta) return target;
  return current + Math.sign(delta) * maxDelta;
}

export function isFiniteNumber(x: unknown): x is number {
  return typeof x === "number" && Number.isFinite(x);
}

/** Lower index (0-based) and fraction for an ascending axis (clamped). */
export function axisPosition(axis: readonly number[], x: number): [number, number] {
  const n = axis.length;
  if (x <= axis[0]) return [0, 0];
  if (x >= axis[n - 1]) return [n - 2, 1];
  let lo = 0;
  let hi = n - 1;
  while (hi - lo > 1) {
    const mid = (lo + hi) >> 1;
    if (axis[mid] <= x) lo = mid;
    else hi = mid;
  }
  return [lo, (x - axis[lo]) / (axis[hi] - axis[lo])];
}

/** Piecewise-linear lookup in an ascending axis. Values outside the axis clamp. */
export function interp1(axis: readonly number[], values: readonly number[], x: number): number {
  const n = axis.length;
  if (x <= axis[0]) return values[0];
  if (x >= axis[n - 1]) return values[n - 1];
  const [lo, t] = axisPosition(axis, x);
  return values[lo] + (values[lo + 1] - values[lo]) * t;
}

/** Bilinear lookup in cells[row][col]; rows follow rowAxis (load), cols follow colAxis (rpm). */
export function bilinear(
  rowAxis: readonly number[],
  colAxis: readonly number[],
  cells: readonly (readonly number[])[],
  row: number,
  col: number,
): number {
  const [r, rt] = axisPosition(rowAxis, row);
  const [c, ct] = axisPosition(colAxis, col);
  const a = cells[r][c];
  const b = cells[r][c + 1];
  const d = cells[r + 1][c];
  const e = cells[r + 1][c + 1];
  const top = a + (b - a) * ct;
  const bottom = d + (e - d) * ct;
  return top + (bottom - top) * rt;
}

/** Luau-compatible rounding: floor(x / step + 0.5) * step. */
export function round(x: number, step = 1): number {
  return Math.floor(x / step + 0.5) * step;
}

export function sum(list: readonly number[]): number {
  let total = 0;
  for (const v of list) total += v;
  return total;
}

/** Luau `%` (floored modulo; the sign follows the divisor). */
export function mod(a: number, b: number): number {
  return a - Math.floor(a / b) * b;
}
