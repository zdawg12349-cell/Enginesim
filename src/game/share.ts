// Build share codes. A code carries a build's engine, parts, active tune and
// paint, so a friend can load it into the visitor stand, look at it, hear it
// and run it on their own dyno. It never carries performance numbers: the
// receiving game recomputes everything from the parts and tune, and a code
// is sanitised exactly like a saved game before it is used.
//
// Format: "EW1." + base64url(JSON payload) + "." + FNV-1a checksum (hex).

import { getEngine } from "../data/engines";
import * as Ecu from "../sim/ecu";
import { isPlainObject } from "../util/validate";
import { sanitizeBuild, type Build } from "./profile";

export const PREFIX = "EW1";
export const MAX_CODE_LENGTH = 12000;

function fnv1a(text: string): string {
  let h = 0x811c9dc5;
  for (let i = 0; i < text.length; i++) {
    h ^= text.charCodeAt(i);
    h = Math.imul(h, 0x01000193) >>> 0;
  }
  return h.toString(16).padStart(8, "0");
}

function toBase64Url(text: string): string {
  const bytes = new TextEncoder().encode(text);
  let binary = "";
  for (const b of bytes) binary += String.fromCharCode(b);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/, "");
}

function fromBase64Url(text: string): string {
  const b64 = text.replace(/-/g, "+").replace(/_/g, "/");
  const binary = atob(b64 + "=".repeat((4 - (b64.length % 4)) % 4));
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return new TextDecoder("utf-8", { fatal: true }).decode(bytes);
}

const round = (x: number, digits: number): number => {
  const f = 10 ** digits;
  return Math.round(x * f) / f;
};

function compactTune(tune: Ecu.Tune): Ecu.Tune {
  const t = Ecu.copy(tune);
  t.ignition = t.ignition.map((row) => row.map((v) => round(v, 2)));
  t.afr = t.afr.map((row) => row.map((v) => round(v, 3)));
  t.boost = t.boost.map((v) => round(v, 2));
  t.dieselFuel = t.dieselFuel.map((v) => round(v, 3));
  return t;
}

/** Share code for a build (its active tune only). */
export function encode(build: Build): string {
  const payload = {
    e: build.engineId,
    n: build.name,
    i: build.installed,
    t: compactTune(build.tunes[build.activeTune]),
    tn: build.tuneNames[build.activeTune],
    p: build.paint,
  };
  const body = toBase64Url(JSON.stringify(payload));
  return `${PREFIX}.${body}.${fnv1a(body)}`;
}

export type Decoded = [true, Build] | [false, string];

/** Parses and sanitises a share code into a stand-alone build (id "visitor"). */
export function decode(code: unknown, now: number): Decoded {
  if (typeof code !== "string") return [false, "Paste a share code first."];
  const trimmed = code.replace(/\s+/g, "");
  if (trimmed.length === 0) return [false, "Paste a share code first."];
  if (trimmed.length > MAX_CODE_LENGTH) return [false, "That code is too long to be a build code."];
  const parts = trimmed.split(".");
  if (parts.length !== 3 || parts[0] !== PREFIX) return [false, "That is not an Engine Workshop build code."];
  const [, body, sum] = parts;
  if (fnv1a(body) !== sum.toLowerCase()) return [false, "The code is damaged (checksum mismatch). Copy it again."];
  let payload: unknown;
  try {
    payload = JSON.parse(fromBase64Url(body));
  } catch {
    return [false, "The code could not be read."];
  }
  if (!isPlainObject(payload)) return [false, "The code could not be read."];
  const engine = getEngine(payload.e);
  if (!engine) return [false, "The code names an engine this version does not have."];
  const tune = Ecu.sanitize(engine.id, payload.t);
  const build = sanitizeBuild(
    {
      engineId: engine.id,
      name: payload.n,
      installed: payload.i,
      tunes: [tune, tune, tune],
      tuneNames: [payload.tn],
      activeTune: 0,
      paint: payload.p,
    },
    "visitor",
    now,
  );
  if (!build) return [false, "The code could not be read."];
  build.completedOnce = true;
  return [true, build];
}
