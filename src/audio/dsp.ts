// Signal-processing building blocks for the sound synthesiser: a seeded
// random generator, RBJ biquads, a pipe-resonance comb, steady-state
// (periodic) filtering, exactly periodic band-limited noise via FFT, and
// impulse kernels added with wrap-around so every loop repeats seamlessly.

// ---------------------------------------------------------------------------
// Random numbers
// ---------------------------------------------------------------------------

/** 128-bit string hash (cyrb128) used to seed generators by key. */
function hash128(text: string): [number, number, number, number] {
  let h1 = 1779033703;
  let h2 = 3144134277;
  let h3 = 1013904242;
  let h4 = 2773480762;
  for (let i = 0; i < text.length; i++) {
    const k = text.charCodeAt(i);
    h1 = h2 ^ Math.imul(h1 ^ k, 597399067);
    h2 = h3 ^ Math.imul(h2 ^ k, 2869860233);
    h3 = h4 ^ Math.imul(h3 ^ k, 951274213);
    h4 = h1 ^ Math.imul(h4 ^ k, 2716044179);
  }
  h1 = Math.imul(h3 ^ (h1 >>> 18), 597399067);
  h2 = Math.imul(h4 ^ (h2 >>> 22), 2869860233);
  h3 = Math.imul(h1 ^ (h3 >>> 17), 951274213);
  h4 = Math.imul(h2 ^ (h4 >>> 19), 2716044179);
  h1 ^= h2 ^ h3 ^ h4;
  h2 ^= h1;
  h3 ^= h1;
  h4 ^= h1;
  return [h1 >>> 0, h2 >>> 0, h3 >>> 0, h4 >>> 0];
}

/** Deterministic generator (sfc32) seeded from a list of keys. */
export class Rng {
  private a: number;
  private b: number;
  private c: number;
  private d: number;
  private spare?: number;

  constructor(...keys: unknown[]) {
    [this.a, this.b, this.c, this.d] = hash128(keys.map((k) => String(k)).join("|"));
    for (let i = 0; i < 12; i++) this.next();
  }

  private next(): number {
    const t = (((this.a + this.b) | 0) + this.d) | 0;
    this.d = (this.d + 1) | 0;
    this.a = this.b ^ (this.b >>> 9);
    this.b = (this.c + (this.c << 3)) | 0;
    this.c = (this.c << 21) | (this.c >>> 11);
    this.c = (this.c + t) | 0;
    return (t >>> 0) / 4294967296;
  }

  /** Uniform in [0, 1). */
  random(): number {
    return this.next();
  }

  uniform(lo: number, hi: number): number {
    return lo + (hi - lo) * this.next();
  }

  /** Normal with the given mean and standard deviation (Box-Muller). */
  normal(mean = 0, sd = 1): number {
    let z: number;
    if (this.spare !== undefined) {
      z = this.spare;
      this.spare = undefined;
    } else {
      let u = 0;
      while (u <= 1e-12) u = this.next();
      const v = this.next();
      const r = Math.sqrt(-2 * Math.log(u));
      z = r * Math.cos(2 * Math.PI * v);
      this.spare = r * Math.sin(2 * Math.PI * v);
    }
    return mean + sd * z;
  }

  normals(n: number): Float64Array {
    const out = new Float64Array(n);
    for (let i = 0; i < n; i++) out[i] = this.normal();
    return out;
  }
}

// ---------------------------------------------------------------------------
// Filters
// ---------------------------------------------------------------------------

export type BiquadKind = "lp" | "hp" | "bp" | "peak";

export interface Coefficients {
  b: [number, number, number];
  a: [number, number, number];
}

/** Feedback comb with a one-pole lowpass in the loop (pipe resonance):
 *  y[n] = x[n] + g1 y[n - d] + g2 y[n - d - 1]. */
export interface CombSpec {
  comb: true;
  d: number;
  g1: number;
  g2: number;
}

export type FilterSpec = Coefficients | CombSpec;

/** RBJ cookbook biquad coefficients (normalised so a0 = 1). */
export function biquad(kind: BiquadKind, f: number, q: number, sr: number, gainDb = 0): Coefficients {
  const fc = Math.min(Math.max(f, 10), sr * 0.45);
  const w = (2 * Math.PI * fc) / sr;
  const cw = Math.cos(w);
  const sw = Math.sin(w);
  const alpha = sw / (2 * q);
  const A = 10 ** (gainDb / 40);
  let b: number[];
  let a: number[];
  switch (kind) {
    case "lp":
      b = [(1 - cw) / 2, 1 - cw, (1 - cw) / 2];
      a = [1 + alpha, -2 * cw, 1 - alpha];
      break;
    case "hp":
      b = [(1 + cw) / 2, -(1 + cw), (1 + cw) / 2];
      a = [1 + alpha, -2 * cw, 1 - alpha];
      break;
    case "bp":
      b = [alpha, 0, -alpha];
      a = [1 + alpha, -2 * cw, 1 - alpha];
      break;
    default:
      b = [1 + alpha * A, -2 * cw, 1 - alpha * A];
      a = [1 + alpha / A, -2 * cw, 1 - alpha / A];
  }
  const a0 = a[0];
  return { b: [b[0] / a0, b[1] / a0, b[2] / a0], a: [1, a[1] / a0, a[2] / a0] };
}

/** Pipe-resonance comb: delay (s), feedback and loop damping. */
export function comb(delaySeconds: number, feedback: number, damping: number, sr: number): CombSpec {
  return { comb: true, d: Math.max(2, Math.round(delaySeconds * sr)), g1: feedback * (1 - damping), g2: feedback * damping };
}

/** Filters y in place from rest (transposed direct form II, as scipy's lfilter). */
export function applyFilter(y: Float64Array, spec: FilterSpec): void {
  const n = y.length;
  if ("comb" in spec) {
    // In place: y[i - d] and y[i - d - 1] already hold outputs.
    const { d, g1, g2 } = spec;
    for (let i = d; i < n; i++) y[i] += g1 * y[i - d] + (i > d ? g2 * y[i - d - 1] : 0);
    return;
  }
  const [b0, b1, b2] = spec.b;
  const a1 = spec.a[1];
  const a2 = spec.a[2];
  let z1 = 0;
  let z2 = 0;
  for (let i = 0; i < n; i++) {
    const x = y[i];
    const out = b0 * x + z1;
    z1 = b1 * x - a1 * out + z2;
    z2 = b2 * x - a2 * out;
    y[i] = out;
  }
}

/** Runs a signal through a cascade once (from rest). */
export function lfilter(x: ArrayLike<number>, filters: FilterSpec[]): Float64Array {
  const y = Float64Array.from(x);
  for (const f of filters) applyFilter(y, f);
  return y;
}

/** Steady-state response of a cascade to a periodic input (one period):
 *  the input repeated settle + 1 times, filtered, last period kept. */
export function periodicChain(x: ArrayLike<number>, filters: FilterSpec[], settle = 4): Float64Array {
  const n = x.length;
  const y = new Float64Array(n * (settle + 1));
  for (let p = 0; p <= settle; p++) y.set(x, p * n);
  for (const f of filters) applyFilter(y, f);
  return y.slice(settle * n);
}

// ---------------------------------------------------------------------------
// FFT (radix-2, with Bluestein's algorithm for other lengths)
// ---------------------------------------------------------------------------

function fftPow2(re: Float64Array, im: Float64Array, inverse: boolean): void {
  const n = re.length;
  for (let i = 1, j = 0; i < n; i++) {
    let bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) {
      let t = re[i];
      re[i] = re[j];
      re[j] = t;
      t = im[i];
      im[i] = im[j];
      im[j] = t;
    }
  }
  for (let len = 2; len <= n; len <<= 1) {
    const ang = ((inverse ? 2 : -2) * Math.PI) / len;
    const wr = Math.cos(ang);
    const wi = Math.sin(ang);
    const half = len >> 1;
    for (let i = 0; i < n; i += len) {
      let cr = 1;
      let ci = 0;
      for (let k = 0; k < half; k++) {
        const a = i + k;
        const b = a + half;
        const xr = re[b] * cr - im[b] * ci;
        const xi = re[b] * ci + im[b] * cr;
        re[b] = re[a] - xr;
        im[b] = im[a] - xi;
        re[a] += xr;
        im[a] += xi;
        const nr = cr * wr - ci * wi;
        ci = cr * wi + ci * wr;
        cr = nr;
      }
    }
  }
}

/** In-place DFT of any length (unscaled; inverse uses e^{+i}). */
export function dft(re: Float64Array, im: Float64Array, inverse = false): void {
  const n = re.length;
  if (n <= 1) return;
  if ((n & (n - 1)) === 0) {
    fftPow2(re, im, inverse);
    return;
  }
  // Bluestein: express the DFT as a convolution with a chirp.
  let m = 1;
  while (m < 2 * n - 1) m <<= 1;
  const sign = inverse ? 1 : -1;
  const cr = new Float64Array(n);
  const ci = new Float64Array(n);
  for (let k = 0; k < n; k++) {
    // k^2 mod 2n keeps the angle accurate for large k.
    const kk = (k * k) % (2 * n);
    const ang = (sign * Math.PI * kk) / n;
    cr[k] = Math.cos(ang);
    ci[k] = Math.sin(ang);
  }
  const ar = new Float64Array(m);
  const ai = new Float64Array(m);
  for (let k = 0; k < n; k++) {
    ar[k] = re[k] * cr[k] - im[k] * ci[k];
    ai[k] = re[k] * ci[k] + im[k] * cr[k];
  }
  const br = new Float64Array(m);
  const bi = new Float64Array(m);
  br[0] = cr[0];
  bi[0] = -ci[0];
  for (let k = 1; k < n; k++) {
    br[k] = br[m - k] = cr[k];
    bi[k] = bi[m - k] = -ci[k];
  }
  fftPow2(ar, ai, false);
  fftPow2(br, bi, false);
  for (let k = 0; k < m; k++) {
    const r = ar[k] * br[k] - ai[k] * bi[k];
    ai[k] = ar[k] * bi[k] + ai[k] * br[k];
    ar[k] = r;
  }
  fftPow2(ar, ai, true);
  for (let k = 0; k < n; k++) {
    const r = ar[k] / m;
    const i = ai[k] / m;
    re[k] = r * cr[k] - i * ci[k];
    im[k] = r * ci[k] + i * cr[k];
  }
}

/** Real signal of length n from its half spectrum (numpy irfft semantics). */
export function irfft(specRe: Float64Array, specIm: Float64Array, n: number): Float64Array {
  const re = new Float64Array(n);
  const im = new Float64Array(n);
  const bins = Math.floor(n / 2) + 1;
  for (let k = 0; k < bins && k < specRe.length; k++) {
    re[k] = specRe[k];
    im[k] = specIm[k];
  }
  // DC (and Nyquist for even n) are real.
  im[0] = 0;
  if (n % 2 === 0) im[n / 2] = 0;
  for (let k = 1; k < bins; k++) {
    const j = n - k;
    if (j === k) continue;
    re[j] = re[k];
    im[j] = -im[k];
  }
  dft(re, im, true);
  for (let i = 0; i < n; i++) re[i] /= n;
  return re;
}

/** Band-limited noise exactly periodic over n samples (unit standard deviation).
 *  tilt: spectral slope in dB/octave (0 white, -3 pink). */
export function periodicNoise(n: number, rng: Rng, lo: number, hi: number, sr: number, tilt = 0): Float64Array {
  const bins = Math.floor(n / 2) + 1;
  const sre = new Float64Array(bins);
  const sim = new Float64Array(bins);
  for (let k = 0; k < bins; k++) {
    sre[k] = rng.normal();
    sim[k] = rng.normal();
  }
  const ref = Math.max(lo, 1);
  for (let k = 0; k < bins; k++) {
    const f = (k * sr) / n;
    let g = 0;
    if (f >= lo && f <= hi) {
      g = (Math.max(f, 1) / ref) ** (tilt / 6.02);
      // Soft band edges.
      const e1 = Math.min(1, Math.max(0, (f - lo * 0.8) / (lo * 0.2 + 1e-9)));
      const e2 = Math.min(1, Math.max(0, (hi * 1.2 - f) / (hi * 0.2)));
      g *= e1 * e2;
    }
    sre[k] *= g;
    sim[k] *= g;
  }
  const x = irfft(sre, sim, n);
  let mean = 0;
  for (let i = 0; i < n; i++) mean += x[i];
  mean /= n;
  let v = 0;
  for (let i = 0; i < n; i++) v += (x[i] - mean) ** 2;
  const sd = Math.sqrt(v / n) + 1e-12;
  for (let i = 0; i < n; i++) x[i] /= sd;
  return x;
}

// ---------------------------------------------------------------------------
// Kernels and levels
// ---------------------------------------------------------------------------

export type Kernel = (tau: number) => number;

/** Adds kernel(tau) * amp at time t (s), wrapping around the end (periodic). */
export function addKernel(out: Float64Array, t: number, amp: number, kernel: Kernel, length: number, sr: number): void {
  const n = out.length;
  const start = Math.floor(t * sr);
  const count = Math.floor(length * sr) + 2;
  for (let idx = start; idx < start + count; idx++) {
    const tau = idx / sr - t;
    if (tau < 0) continue;
    const i = ((idx % n) + n) % n;
    out[i] += kernel(tau) * amp;
  }
}

/** Exhaust blowdown pulse: fast rise, exponential decay. */
export function blowdown(rise: number, decay: number): Kernel {
  return (tau) => {
    const x = tau / rise;
    return x * Math.exp(1 - x) * Math.exp(-tau / decay);
  };
}

/** Decaying sinusoid (a struck resonance). */
export function ring(freq: number, decay: number, phase = 0): Kernel {
  return (tau) => Math.sin(2 * Math.PI * freq * tau + phase) * Math.exp(-tau / decay);
}

export function softLimit(x: Float64Array, peakDb: number): Float64Array {
  const peak = 10 ** (peakDb / 20);
  for (let i = 0; i < x.length; i++) x[i] = peak * Math.tanh(x[i] / peak);
  return x;
}

export const TARGET_RMS_DB = -20;
export const PEAK_DB = -1.5;

/** Removes DC, sets the RMS level and soft-limits the peaks. */
export function normalise(input: ArrayLike<number>, rmsDb = TARGET_RMS_DB, peakDb = PEAK_DB): Float64Array {
  const n = input.length;
  const x = new Float64Array(n);
  let mean = 0;
  for (let i = 0; i < n; i++) mean += input[i];
  mean /= Math.max(n, 1);
  let sq = 0;
  for (let i = 0; i < n; i++) {
    x[i] = input[i] - mean;
    sq += x[i] * x[i];
  }
  const rms = Math.sqrt(sq / Math.max(n, 1)) + 1e-12;
  const g = 10 ** (rmsDb / 20) / rms;
  for (let i = 0; i < n; i++) x[i] *= g;
  return softLimit(x, peakDb);
}

export function normalisePeak(input: ArrayLike<number>, peakDb = -3): Float64Array {
  let m = 1e-12;
  for (let i = 0; i < input.length; i++) m = Math.max(m, Math.abs(input[i]));
  const g = 10 ** (peakDb / 20) / m;
  const out = new Float64Array(input.length);
  for (let i = 0; i < input.length; i++) out[i] = input[i] * g;
  return out;
}

/** Linear fade in and out (seconds). */
export function fade(input: Float64Array, sr: number, fin = 0.002, fout = 0.02): Float64Array {
  const x = Float64Array.from(input);
  const a = Math.floor(fin * sr);
  const b = Math.floor(fout * sr);
  for (let i = 0; i < a && i < x.length; i++) x[i] *= a > 1 ? i / (a - 1) : 0;
  for (let i = 0; i < b && i < x.length; i++) x[x.length - 1 - i] *= b > 1 ? i / (b - 1) : 0;
  return x;
}

export function hanning(n: number): Float64Array {
  const w = new Float64Array(n);
  if (n === 1) w[0] = 1;
  for (let i = 0; i < n && n > 1; i++) w[i] = 0.5 - 0.5 * Math.cos((2 * Math.PI * i) / (n - 1));
  return w;
}

export function rms(x: ArrayLike<number>): number {
  let s = 0;
  for (let i = 0; i < x.length; i++) s += x[i] * x[i];
  return Math.sqrt(s / Math.max(x.length, 1));
}
