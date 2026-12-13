// Defensive validators for data that comes from outside the simulation:
// UI input, saved games (localStorage can be edited by hand) and share codes.
// Every function returns a Result: [true, value] or [false, reason].

export type Result<T> = [true, T] | [false, string];

export function finite(x: unknown): x is number {
  return typeof x === "number" && Number.isFinite(x);
}

function fmt(n: number): string {
  return String(Number(n.toPrecision(6)));
}

export function number(x: unknown, lo: number, hi: number): Result<number> {
  if (!finite(x)) return [false, "expected a finite number"];
  if (x < lo || x > hi) return [false, `number out of range [${fmt(lo)}, ${fmt(hi)}]`];
  return [true, x];
}

export function integer(x: unknown, lo: number, hi: number): Result<number> {
  const r = number(x, lo, hi);
  if (!r[0]) return r;
  if (r[1] % 1 !== 0) return [false, "expected an integer"];
  return r;
}

export function boolean(x: unknown): Result<boolean> {
  if (typeof x !== "boolean") return [false, "expected a boolean"];
  return [true, x];
}

// eslint-disable-next-line no-control-regex
const CONTROL = /[\u0000-\u001f\u007f]/;

/** Strings: length-limited, no control characters. */
export function string(x: unknown, maxLength: number): Result<string> {
  if (typeof x !== "string") return [false, "expected a string"];
  if (x.length === 0 || x.length > maxLength) return [false, "string length out of range"];
  if (CONTROL.test(x)) return [false, "string contains control characters"];
  return [true, x];
}

/** Identifiers used as table keys (engine ids, part ids, setting keys). */
export function id(x: unknown): Result<string> {
  if (typeof x !== "string" || x.length === 0 || x.length > 48) return [false, "invalid id"];
  if (!/^[A-Za-z0-9_\-|*]+$/.test(x)) return [false, "invalid id characters"];
  return [true, x];
}

export function oneOf<T>(x: unknown, allowed: ReadonlySet<T> | Record<string, unknown>): Result<T> {
  if (allowed instanceof Set) {
    if (!allowed.has(x as T)) return [false, "value not allowed"];
    return [true, x as T];
  }
  if (typeof x !== "string" || !Object.prototype.hasOwnProperty.call(allowed, x)) return [false, "value not allowed"];
  return [true, x as T];
}

export function isPlainObject(x: unknown): x is Record<string, unknown> {
  if (typeof x !== "object" || x === null || Array.isArray(x)) return false;
  const proto = Object.getPrototypeOf(x);
  return proto === Object.prototype || proto === null;
}

/** A plain object with a bounded number of keys. */
export function plainTable(x: unknown, maxKeys: number): Result<Record<string, unknown>> {
  if (!isPlainObject(x)) return [false, "expected a table"];
  if (Object.keys(x).length > maxKeys) return [false, "table too large"];
  return [true, x];
}

/** Dense array of exactly `length` finite numbers within [lo, hi]. */
export function numberArray(x: unknown, length: number, lo: number, hi: number): Result<number[]> {
  if (!Array.isArray(x) || x.length !== length) return [false, "expected an array of " + length + " numbers"];
  for (let i = 0; i < length; i++) {
    if (!number(x[i], lo, hi)[0]) return [false, "array element " + (i + 1) + " invalid"];
  }
  return [true, x as number[]];
}

/** Build/preset names: printable, trimmed, 1..32 chars. */
export function displayName(x: unknown): Result<string> {
  if (typeof x !== "string") return [false, "expected a name"];
  const trimmed = x.trim();
  if (trimmed.length === 0 || trimmed.length > 32) return [false, "name must be 1-32 characters"];
  if (CONTROL.test(trimmed) || /[<>]/.test(trimmed)) return [false, "name contains invalid characters"];
  return [true, trimmed];
}
