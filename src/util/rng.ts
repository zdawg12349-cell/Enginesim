// Small deterministic PRNG (Marsaglia xorshift32 with a seed scrambler).
// Used where reproducibility matters: daily challenge selection and cosmetic
// event timing (exhaust pops). Engine damage NEVER uses randomness.

function scramble(seed: number): number {
  // Fold arbitrary (possibly huge / negative / fractional) seeds into 32 bits.
  let s = Math.floor(Math.abs(seed)) % 4294967296;
  s = (s ^ 0x9e3779b9) >>> 0;
  s = (s ^ (s << 6)) >>> 0;
  s = (s ^ (s >>> 11)) >>> 0;
  if (s === 0) s = 0x1234567;
  return s;
}

export class Rng {
  private state: number;

  constructor(seed: number) {
    this.state = scramble(seed);
    // Warm up so nearby seeds diverge quickly.
    for (let i = 0; i < 4; i++) this.nextUInt();
  }

  nextUInt(): number {
    let x = this.state;
    x = (x ^ (x << 13)) >>> 0;
    x = (x ^ (x >>> 17)) >>> 0;
    x = (x ^ (x << 5)) >>> 0;
    this.state = x;
    return x;
  }

  /** Uniform float in [0, 1). */
  next(): number {
    return this.nextUInt() / 4294967296;
  }

  range(lo: number, hi: number): number {
    return lo + (hi - lo) * this.next();
  }

  /** Integer in [lo, hi] inclusive. */
  int(lo: number, hi: number): number {
    return lo + Math.floor(this.next() * (hi - lo + 1));
  }

  /** Fisher-Yates shuffle in place, identical in sequence to the original 1-based version. */
  shuffle<T>(list: T[]): T[] {
    for (let i = list.length; i >= 2; i--) {
      const j = this.int(1, i);
      const a = list[i - 1];
      list[i - 1] = list[j - 1];
      list[j - 1] = a;
    }
    return list;
  }
}
