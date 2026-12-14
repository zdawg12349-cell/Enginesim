// Procedural engine models. Two layers:
//  1. Port fidelity: the TypeScript builders must produce the same parts as
//     the original Luau ModelBuilder. Golden data from
//     tests/tools/export_web_models.luau (Lune; in the git history up to
//     commit 8ce85e5, with the rest of the Luau version): an order-independent digest
//     of every slot of 1,500+ builds, plus every part in detail for the stock
//     builds and the mixed "kit" builds. Luau geometry is single precision,
//     hence the tolerances.
//  2. The model invariants of the original test suite: sane bounded parts,
//     kinematics, cam lobes at peak lift, turbo hardware, stand clearance...
import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { gunzipSync } from "node:zlib";
import { ENGINES, getEngine, type EngineDef } from "../src/data/engines";
import { PARTS, getPart } from "../src/data/parts";
import { SLOTS } from "../src/data/slots";
import { derive } from "../src/sim/buildModel";
import { fitsEngine } from "../src/sim/compatibility";
import * as Geo from "../src/view/engineGeometry";
import type { Layout } from "../src/view/engineGeometry";
import { CF, V3 } from "../src/view/math3d";
import * as MB from "../src/view/modelBuilder";
import { diagnostics, type SlotBuild } from "../src/view/parts";
import * as Plan from "../src/view/plan";
import type { PlanData } from "../src/view/plan";
import * as Pose from "../src/view/pose";
import * as WL from "../src/view/workshopLayout";

/* eslint-disable @typescript-eslint/no-explicit-any */
const G: any = JSON.parse(gunzipSync(readFileSync(join(__dirname, "golden", "models.json.gz"))).toString("utf8"));

/** Empty Luau tables arrive as {} in JSON; treat them as empty lists. */
function arr<T>(x: unknown): T[] {
  return Array.isArray(x) ? (x as T[]) : [];
}

const TAU = 2 * Math.PI;
const MAX_PARTS = 1100;
const MAX_EXTENT = 12;

function comps(cf: CF): number[] {
  const p = cf.position;
  const r = cf.rightVector;
  const u = cf.upVector;
  const b = cf.backVector;
  return [p.x, p.y, p.z, r.x, u.x, b.x, r.y, u.y, b.y, r.z, u.z, b.z];
}

function near(a: number, b: number, tol: number): boolean {
  return Math.abs(a - b) <= tol;
}

function nearList(a: number[], b: number[], tol: number): boolean {
  return a.length === b.length && a.every((x, i) => near(x, b[i], tol));
}

function context(engine: EngineDef, installed: Record<string, string>): { layout: Layout; plan: PlanData } {
  const spec = derive(engine.id, installed);
  const layout = Geo.layout(engine, spec);
  return { layout, plan: Plan.compute(layout, installed) };
}

function buildAll(engine: EngineDef, installed: Record<string, string>) {
  const { layout, plan } = context(engine, installed);
  const builds: Record<string, SlotBuild> = {};
  for (const slot of SLOTS) {
    const partId = installed[slot.key];
    if (partId) builds[slot.key] = MB.buildSlot(engine, layout, plan, installed, slot.key, partId);
  }
  return { builds, layout, plan };
}

// ---------------------------------------------------------------------------
// Digest (mirrors digestSlot in the Lune exporter)
// ---------------------------------------------------------------------------

interface Digest {
  slot: string;
  partId: string;
  internal: boolean;
  approach: number[];
  explode: number[];
  n: number;
  counts: Record<string, number>;
  sums: Record<string, number[]>;
  anchors: Record<string, number[]>;
}

function digest(sb: SlotBuild): Digest {
  const counts: Record<string, number> = {};
  const sums: Record<string, number[]> = {};
  const count = (key: string): void => {
    counts[key] = (counts[key] ?? 0) + 1;
  };
  const add = (key: string, values: readonly number[]): void => {
    let cur = sums[key];
    if (!cur) {
      cur = new Array<number>(values.length).fill(0);
      sums[key] = cur;
    }
    values.forEach((x, i) => (cur[i] += x));
  };
  const addValue = (key: string, v: unknown): void => {
    if (typeof v === "number") add(key, [v]);
    else if (v instanceof V3) add(key, [v.x, v.y, v.z]);
    else if (v instanceof CF) add(key, comps(v));
    else if (typeof v === "string" || typeof v === "boolean") count(`${key}=${String(v)}`);
  };
  for (const p of sb.parts) {
    count("name:" + p.name);
    count("shape:" + p.shape);
    count("material:" + p.look.material);
    if (p.cut) count("flag:c");
    if (p.glow) count("flag:g");
    if (p.cover) count("flag:v");
    if (p.castShadow) count("flag:s");
    if (p.paintZone) count("zone:" + p.paintZone);
    if (p.label) {
      count(`label:${p.label.face}:${p.label.text}`);
      add("labelColor", p.label.color);
    }
    const pos = p.cf.position;
    const size = p.size;
    add("cf", comps(p.cf));
    add("home", comps(sb.home.get(p) as CF));
    add("size", [size.x, size.y, size.z]);
    add("mix", [pos.dot(pos), pos.x * size.x + pos.y * size.y + pos.z * size.z, (pos.x + 0.37) * (pos.y + 0.71) * (pos.z + 1.13)]);
    add("look", [p.look.color[0], p.look.color[1], p.look.color[2], p.look.reflectance ?? 0, p.transparency]);
  }
  for (const m of sb.movers) {
    count("mover:" + m.kind);
    addValue("moverPart", m.part.cf.position);
    for (const [k, v] of Object.entries(m)) {
      if (k !== "part" && k !== "kind" && v !== undefined) addValue("m." + k, v);
    }
  }
  for (const f of sb.fasteners) {
    count("fastener");
    add("f.parts", [f.parts.length]);
    addValue("f.seat", f.seat);
    addValue("f.axis", f.axis);
    addValue("f.length", f.length);
    for (const p of f.parts) addValue("f.partPos", p.cf.position);
  }
  const anchors: Record<string, number[]> = {};
  for (const [name, cf] of Object.entries(sb.anchors)) anchors[name] = comps(cf);
  return {
    slot: sb.slot,
    partId: sb.partId,
    internal: sb.internal,
    approach: [sb.approach.x, sb.approach.y, sb.approach.z],
    explode: [sb.explode.x, sb.explode.y, sb.explode.z],
    n: sb.parts.length,
    counts,
    sums,
    anchors,
  };
}

function compareDigest(label: string, mine: Digest, want: any, errors: string[]): void {
  const fail = (msg: string): void => {
    errors.push(`${label} ${mine.slot}: ${msg}`);
  };
  if (mine.partId !== want.partId) fail(`partId ${mine.partId} vs ${want.partId}`);
  if (mine.internal !== want.internal) fail(`internal ${mine.internal} vs ${want.internal}`);
  if (!nearList(mine.approach, want.approach, 1e-4)) fail(`approach ${mine.approach} vs ${want.approach}`);
  if (!nearList(mine.explode, want.explode, 1e-4)) fail(`explode ${mine.explode} vs ${want.explode}`);
  if (mine.n !== want.n) fail(`part count ${mine.n} vs ${want.n}`);
  const wantCounts: Record<string, number> = want.counts ?? {};
  for (const key of new Set([...Object.keys(mine.counts), ...Object.keys(wantCounts)])) {
    if (mine.counts[key] !== wantCounts[key]) fail(`count ${key}: ${mine.counts[key]} vs ${wantCounts[key]}`);
  }
  const wantSums: Record<string, number[]> = want.sums ?? {};
  for (const key of new Set([...Object.keys(mine.sums), ...Object.keys(wantSums)])) {
    const a = mine.sums[key];
    const b = arr<number>(wantSums[key]);
    if (!a || a.length !== b.length) {
      fail(`sum ${key} missing (${a ? a.length : "none"} vs ${b.length})`);
      continue;
    }
    for (let i = 0; i < a.length; i++) {
      const tol = 4e-3 + 2e-5 * Math.abs(b[i]);
      if (!near(a[i], b[i], tol)) {
        fail(`sum ${key}[${i}] ${a[i].toFixed(6)} vs ${b[i]}`);
        break;
      }
    }
  }
  const wantAnchors: Record<string, number[]> = want.anchors ?? {};
  for (const name of new Set([...Object.keys(mine.anchors), ...Object.keys(wantAnchors)])) {
    const a = mine.anchors[name];
    const b = wantAnchors[name];
    if (!a || !b) fail(`anchor ${name} ${a ? "extra" : "missing"}`);
    else if (!nearList(a, b, 3e-4)) fail(`anchor ${name} ${a.map((x) => x.toFixed(4))} vs ${b}`);
  }
}

// ---------------------------------------------------------------------------
// Part-by-part comparison (stock and kit builds)
// ---------------------------------------------------------------------------

const PART_TOL = 5e-4;

function compareDetail(label: string, sb: SlotBuild, detail: any, errors: string[]): void {
  const fail = (msg: string): void => {
    errors.push(`${label} ${sb.slot}: ${msg}`);
  };
  const wantParts = arr<any>(detail.parts);
  const used = new Set<number>();
  const match: number[] = [];
  for (const w of wantParts) {
    let best = -1;
    let bestDist = Infinity;
    sb.parts.forEach((p, i) => {
      if (used.has(i) || p.name !== w.n || p.shape !== w.s) return;
      const c = comps(p.cf);
      let dist = 0;
      for (let k = 0; k < 12; k++) dist = Math.max(dist, Math.abs(c[k] - w.f[k]));
      dist = Math.max(dist, Math.abs(p.size.x - w.z[0]), Math.abs(p.size.y - w.z[1]), Math.abs(p.size.z - w.z[2]));
      if (dist < bestDist) {
        bestDist = dist;
        best = i;
      }
    });
    match.push(best);
    if (best < 0 || bestDist > PART_TOL) {
      fail(`no match for ${w.s} ${w.n} at ${w.f.slice(0, 3)} size ${w.z} (closest ${bestDist.toFixed(5)})`);
      continue;
    }
    used.add(best);
    const p = sb.parts[best];
    const what = `${w.n}@${w.f.slice(0, 3)}`;
    const c = p.look.color;
    if (Math.abs(c[0] - w.k[0]) > 1 || Math.abs(c[1] - w.k[1]) > 1 || Math.abs(c[2] - w.k[2]) > 1) fail(`${what} colour ${c} vs ${w.k}`);
    if (p.look.material !== w.m) fail(`${what} material ${p.look.material} vs ${w.m}`);
    if (!near(p.look.reflectance ?? 0, w.r, 1e-4)) fail(`${what} reflectance ${p.look.reflectance} vs ${w.r}`);
    if (!near(p.transparency, w.t, 1e-4)) fail(`${what} transparency ${p.transparency} vs ${w.t}`);
    const flags = (p.cut ? "c" : "") + (p.glow ? "g" : "") + (p.cover ? "v" : "") + (p.castShadow ? "s" : "");
    if (flags !== w.x) fail(`${what} flags ${flags} vs ${w.x}`);
    if ((p.paintZone ?? null) !== (w.p ?? null)) fail(`${what} paint zone ${p.paintZone} vs ${w.p}`);
    const wl = w.l;
    if (wl || p.label) {
      if (!wl || !p.label || p.label.face !== wl[0] || p.label.text !== wl[1] || p.label.color.some((x, i) => Math.abs(x - wl[2][i]) > 1)) {
        fail(`${what} label ${JSON.stringify(p.label)} vs ${JSON.stringify(wl)}`);
      }
    }
    const home = comps(sb.home.get(p) as CF);
    if (!nearList(home, w.h ?? w.f, PART_TOL)) fail(`${what} home ${home.map((x) => x.toFixed(4))} vs ${w.h ?? w.f}`);
  }
  if (wantParts.length !== sb.parts.length) fail(`${sb.parts.length} parts vs ${wantParts.length}`);

  // Movers: same kind and parameters on the matched part.
  for (const wm of arr<any>(detail.movers)) {
    const part = sb.parts[match[wm.part]];
    const m = sb.movers.find((x) => x.part === part);
    if (!m) {
      fail(`no mover on ${wantParts[wm.part]?.n}`);
      continue;
    }
    const mine = m as unknown as Record<string, unknown>;
    for (const [k, v] of Object.entries(wm)) {
      if (k === "part") continue;
      const a = mine[k];
      const ok =
        v && typeof v === "object" && "v" in v
          ? a instanceof V3 && nearList([a.x, a.y, a.z], (v as any).v, PART_TOL)
          : v && typeof v === "object" && "cf" in v
            ? a instanceof CF && nearList(comps(a), (v as any).cf, PART_TOL)
            : typeof v === "number"
              ? typeof a === "number" && near(a, v, 1e-5 + 1e-6 * Math.abs(v))
              : a === v;
      if (!ok) fail(`mover ${m.kind} on ${part.name} field ${k}: ${String(a)} vs ${JSON.stringify(v)}`);
    }
    for (const [k, v] of Object.entries(mine)) {
      if (k !== "part" && v !== undefined && !(k in wm)) fail(`mover ${m.kind} on ${part.name} has extra field ${k}`);
    }
  }
  if (arr(detail.movers).length !== sb.movers.length) fail(`${sb.movers.length} movers vs ${arr(detail.movers).length}`);

  // Fasteners: matched by seat; the same parts, axis and length.
  const usedF = new Set<number>();
  for (const wf of arr<any>(detail.fasteners)) {
    let best = -1;
    let bestDist = Infinity;
    sb.fasteners.forEach((f, i) => {
      if (usedF.has(i)) return;
      const d = Math.max(Math.abs(f.seat.x - wf.seat[0]), Math.abs(f.seat.y - wf.seat[1]), Math.abs(f.seat.z - wf.seat[2]));
      if (d < bestDist) {
        bestDist = d;
        best = i;
      }
    });
    if (best < 0 || bestDist > PART_TOL) {
      fail(`no fastener at ${wf.seat}`);
      continue;
    }
    usedF.add(best);
    const f = sb.fasteners[best];
    if (!nearList([f.axis.x, f.axis.y, f.axis.z], wf.axis, 1e-4)) fail(`fastener axis ${f.axis} vs ${wf.axis}`);
    if (!near(f.length, wf.length, 1e-5)) fail(`fastener length ${f.length} vs ${wf.length}`);
    const mine = f.parts.map((p) => sb.parts.indexOf(p)).sort((a, b) => a - b);
    const want = arr<number>(wf.parts)
      .map((i) => match[i])
      .sort((a, b) => a - b);
    if (mine.join() !== want.join()) fail(`fastener at ${wf.seat} parts ${mine} vs ${want}`);
  }
  if (arr(detail.fasteners).length !== sb.fasteners.length) fail(`${sb.fasteners.length} fasteners vs ${arr(detail.fasteners).length}`);
}

function report(errors: string[]): void {
  if (errors.length > 0) {
    throw new Error(`${errors.length} differences:\n` + errors.slice(0, 40).join("\n"));
  }
}

describe("port fidelity: procedural models", () => {
  const scenarios = arr<any>(G.scenarios);

  it("has golden data for every kind of build", () => {
    const kinds = new Set(scenarios.map((s) => s.kind));
    expect([...kinds].sort()).toEqual(["kit", "stock", "turbo", "variant"]);
    expect(scenarios.length).toBeGreaterThan(1500);
  });

  for (const kind of ["stock", "kit", "turbo", "variant"]) {
    it(`${kind} builds match the original builders`, () => {
      const errors: string[] = [];
      const stockDigests = new Map<string, string>();
      for (const sc of scenarios.filter((s) => s.kind === kind)) {
        const engine = getEngine(sc.engine) as EngineDef;
        const installed: Record<string, string> = sc.installed;
        const { layout, plan } = context(engine, installed);
        const label = sc.name;
        // Plan essentials.
        const wp = sc.plan;
        if (plan.config !== wp.config) errors.push(`${label}: plan config ${plan.config} vs ${wp.config}`);
        if ((plan.intercoolerKind ?? null) !== (wp.intercoolerKind ?? null)) errors.push(`${label}: intercooler ${plan.intercoolerKind} vs ${wp.intercoolerKind}`);
        if (plan.itb !== wp.itb) errors.push(`${label}: itb`);
        if (!near(plan.scale, wp.scale, 1e-6) || !near(plan.pipeDiameter, wp.pipeDiameter, 1e-6)) errors.push(`${label}: plan scale/pipe`);
        if (!nearList([plan.yTop, plan.xMin, plan.xMax], [wp.yTop, wp.xMin, wp.xMax], 1e-5)) errors.push(`${label}: plan envelope`);
        const mp = plan.mergePoint;
        const mi = plan.mufflerIn;
        if (!nearList([mp.x, mp.y, mp.z, mi.x, mi.y, mi.z], [...wp.mergePoint, ...wp.mufflerIn], 1e-4)) errors.push(`${label}: plan exhaust run`);
        if (!nearList(comps(plan.throttle), wp.throttle, 1e-4)) errors.push(`${label}: plan throttle`);
        const wt = arr<any>(wp.turbos);
        if (plan.turbos.length !== wt.length) errors.push(`${label}: ${plan.turbos.length} turbos vs ${wt.length}`);
        plan.turbos.forEach((t, i) => {
          const w = wt[i];
          if (!w || t.index !== w.index || t.role !== w.role || !near(t.size, w.size, 1e-6) || !nearList([t.center.x, t.center.y, t.center.z], w.center, 1e-4)) {
            errors.push(`${label}: turbo ${i + 1} ${t.role} ${t.size} vs ${JSON.stringify(w)}`);
          }
        });
        if (MB.geometryKey(layout) !== sc.geometryKey) errors.push(`${label}: geometry key ${MB.geometryKey(layout)} vs ${sc.geometryKey}`);

        for (const want of arr<any>(sc.slots)) {
          const sb = MB.buildSlot(engine, layout, plan, installed, want.slot, installed[want.slot]);
          const mine = digest(sb);
          compareDigest(label, mine, want, errors);
          if (want.detail) compareDetail(label, sb, want.detail, errors);
          if (kind === "stock") stockDigests.set(`${engine.id}/${want.slot}`, JSON.stringify(mine));
        }
        if (kind === "turbo") {
          // Slots the turbo kit leaves untouched build exactly as in the stock engine.
          const { builds: stock } = buildAll(engine, engine.stock);
          for (const slot of arr<string>(sc.unchanged)) {
            const sb = MB.buildSlot(engine, layout, plan, installed, slot, installed[slot]);
            if (JSON.stringify(digest(sb)) !== JSON.stringify(digest(stock[slot]))) errors.push(`${label}: ${slot} should match stock`);
          }
        }
      }
      report(errors);
    });
  }

  it("slot options match the original", () => {
    const errors: string[] = [];
    for (const engine of ENGINES) {
      for (const slot of SLOTS) {
        const want = arr<string>(G.options[engine.id]?.[slot.key]);
        const mine = MB.slotOptions(engine, slot.key);
        if (mine.join() !== want.join()) errors.push(`${engine.id} ${slot.key}: ${mine} vs ${want}`);
      }
    }
    report(errors);
  });
});

// ---------------------------------------------------------------------------
// Model invariants (ported from the original engine_models suite)
// ---------------------------------------------------------------------------

function bounds(cf: CF, size: V3): [V3, V3] {
  const r = cf.rightVector;
  const u = cf.upVector;
  const l = cf.lookVector;
  const half = new V3(
    Math.abs(r.x) * size.x + Math.abs(u.x) * size.y + Math.abs(l.x) * size.z,
    Math.abs(r.y) * size.x + Math.abs(u.y) * size.y + Math.abs(l.y) * size.z,
    Math.abs(r.z) * size.x + Math.abs(u.z) * size.y + Math.abs(l.z) * size.z,
  ).div(2);
  return [cf.position.sub(half), cf.position.add(half)];
}

function sameCFrame(a: CF, b: CF, tol: number): boolean {
  if (a.position.sub(b.position).magnitude > tol) return false;
  return a.rightVector.dot(b.rightVector) > 1 - tol && a.upVector.dot(b.upVector) > 1 - tol && a.lookVector.dot(b.lookVector) > 1 - tol;
}

const finiteV = (v: V3): boolean => Number.isFinite(v.x) && Number.isFinite(v.y) && Number.isFinite(v.z);

function mayBeEmpty(slot: string, partId: string, plan: PlanData): boolean {
  const mods = getPart(partId)?.mods ?? {};
  if (mods.config === "NA" || (slot === "BlowOff" && mods.kind === "None")) return true;
  return plan.turbos.length === 0 && (slot === "Intercooler" || slot === "Wastegate" || slot === "BlowOff");
}

function checkParts(label: string, sb: SlotBuild): void {
  for (const p of sb.parts) {
    const name = `${label} ${sb.slot}/${p.name}`;
    expect(finiteV(p.size) && p.size.x > 0 && p.size.y > 0 && p.size.z > 0, name + " size").toBe(true);
    expect(p.size.x < MAX_EXTENT && p.size.y < MAX_EXTENT && p.size.z < MAX_EXTENT, name + " oversized").toBe(true);
    expect(finiteV(p.cf.position), name + " position").toBe(true);
    expect(p.cf.position.magnitude < MAX_EXTENT, name + " too far out").toBe(true);
    expect(p.slot, name + " slot").toBe(sb.slot);
    expect(sb.home.has(p), name + " has a home").toBe(true);
  }
  for (const [n, cf] of Object.entries(sb.anchors)) expect(finiteV(cf.position), label + " anchor " + n).toBe(true);
  expect(finiteV(sb.explode), label + " explode").toBe(true);
  expect(Math.abs(sb.approach.magnitude - 1) < 1e-4, label + " approach is a unit vector").toBe(true);
}

function withTurbo(engine: EngineDef, turboId: string): Record<string, string> {
  const installed = { ...engine.stock };
  installed.Turbo = turboId;
  const config = getPart(turboId)?.mods.config;
  const manifold = PARTS.find((p) => p.slot === "ExhaustManifold" && p.mods.mount === config && fitsEngine(p, engine)[0]);
  if (manifold) installed.ExhaustManifold = manifold.id;
  return installed;
}

function anchorsOf(builds: Record<string, SlotBuild>): Set<string> {
  const out = new Set<string>();
  for (const sb of Object.values(builds)) for (const n of Object.keys(sb.anchors)) out.add(n);
  return out;
}

describe("engine models", () => {
  it("builds every stock engine with sane, bounded parts", () => {
    for (const engine of ENGINES) {
      const before = diagnostics.undersized;
      const { builds, plan } = buildAll(engine, engine.stock);
      expect(diagnostics.undersized - before, engine.id + " undersized parts").toBe(0);
      let total = 0;
      for (const [slot, sb] of Object.entries(builds)) {
        checkParts(engine.id, sb);
        total += sb.parts.length;
        if (!mayBeEmpty(slot, sb.partId, plan)) expect(sb.parts.length, `${engine.id} ${slot} has parts`).toBeGreaterThan(0);
      }
      expect(total, engine.id + " part budget").toBeLessThanOrEqual(MAX_PARTS);
    }
  });

  it("builds every compatible part option in every slot of every engine", () => {
    let built = 0;
    for (const engine of ENGINES) {
      for (const slot of SLOTS) {
        for (const partId of MB.slotOptions(engine, slot.key)) {
          const installed = { ...engine.stock, [slot.key]: partId };
          const { layout, plan } = context(engine, installed);
          const before = diagnostics.undersized;
          const sb = MB.buildSlot(engine, layout, plan, installed, slot.key, partId);
          checkParts(`${engine.id} ${partId}`, sb);
          expect(diagnostics.undersized - before, `${engine.id} ${partId} undersized`).toBe(0);
          if (!mayBeEmpty(slot.key, partId, plan)) expect(sb.parts.length, `${engine.id} ${partId} has parts`).toBeGreaterThan(0);
          built += 1;
        }
      }
    }
    expect(built).toBeGreaterThan(500);
  });

  it("slot options only list parts the engine accepts, including the stock part", () => {
    for (const engine of ENGINES) {
      for (const slot of SLOTS) {
        const options = MB.slotOptions(engine, slot.key);
        for (const id of options) {
          const part = getPart(id);
          expect(part?.slot).toBe(slot.key);
          expect(part && fitsEngine(part, engine)[0]).toBe(true);
        }
        const stock = engine.stock[slot.key];
        if (stock) expect(options, `${engine.id} stock ${slot.key}`).toContain(stock);
      }
    }
  });

  it("every moving part starts at its crank-zero pose", () => {
    for (const engine of ENGINES) {
      const { builds, layout } = buildAll(engine, engine.stock);
      let movers = 0;
      for (const sb of Object.values(builds)) {
        for (const m of sb.movers) {
          movers += 1;
          const home = sb.home.get(m.part) as CF;
          const rest = Pose.rest(layout, m, home);
          expect(finiteV(rest.position)).toBe(true);
          expect(sameCFrame(m.part.cf, rest, 1e-4), `${engine.id} ${sb.slot}/${m.part.name} at rest`).toBe(true);
          if (m.kind === "spin" || m.kind === "channel") expect(sameCFrame(rest, home, 1e-4), `${m.part.name} rests at home`).toBe(true);
        }
      }
      expect(movers, engine.id + " has moving parts").toBeGreaterThan(10);
    }
  });

  it("the whole mechanism returns to rest after whole engine cycles", () => {
    const state = Pose.newState();
    state.angles.crank = 30 * TAU;
    for (const engine of ENGINES) {
      const { builds, layout } = buildAll(engine, engine.stock);
      for (const sb of Object.values(builds)) {
        for (const m of sb.movers) {
          const periodic = m.kind !== "spin" || (m.source === "crank" && (m.ratio === 1 || m.ratio === 0.5)) || m.source !== "crank";
          if (periodic && m.kind !== "channel") {
            const home = sb.home.get(m.part) as CF;
            expect(sameCFrame(Pose.of(layout, m, home, state), Pose.rest(layout, m, home), 1e-3), `${engine.id} ${sb.slot}/${m.part.name} periodic`).toBe(true);
          }
        }
      }
    }
  });

  it("rods ride on the crank pins and pistons on the rods", () => {
    const state = Pose.newState();
    for (const engine of ENGINES.filter((e) => e.architecture !== "Rotary")) {
      const { builds, layout } = buildAll(engine, engine.stock);
      for (let step = 0; step <= 11; step++) {
        state.angles.crank = (step * TAU) / 12 + 0.1;
        for (const m of builds.ConnectingRods.movers) {
          if (m.kind !== "rod" && m.kind !== "spin") continue;
          const cyl = (m as { cyl?: number }).cyl as number;
          const c = layout.cylinders[cyl];
          const p = Pose.of(layout, m, builds.ConnectingRods.home.get(m.part) as CF, state).position;
          if (m.part.name === "BigEnd") expect(p.sub(Geo.pinPosition(layout, c, state.angles.crank)).magnitude).toBeLessThan(1e-4);
          else if (m.part.name === "SmallEnd") expect(p.sub(Geo.wristPin(layout, c, state.angles.crank)).magnitude).toBeLessThan(1e-4);
        }
        for (const m of builds.Pistons.movers) {
          const c = layout.cylinders[(m as { cyl: number }).cyl];
          const cf = Pose.of(layout, m, builds.Pistons.home.get(m.part) as CF, state);
          const [lo, hi] = bounds(cf, m.part.size);
          const base = new V3(0, 0, c.z);
          const along = cf.position.sub(base).dot(c.axis);
          expect(along, engine.id + " piston part below deck").toBeLessThan(layout.deck);
          const lateral = cf.position.sub(base).sub(c.axis.mul(along));
          expect(lateral.magnitude, engine.id + " piston part inside bore").toBeLessThan(layout.bore * 0.5);
          expect(hi.z - lo.z, engine.id + " piston fits its pitch").toBeLessThan(layout.spacing + 1e-3);
        }
      }
    }
  });

  it("cam lobes meet their valve train exactly at peak lift", () => {
    const state = Pose.newState();
    let checked = 0;
    for (const engine of ENGINES.filter((e) => e.architecture !== "Rotary")) {
      const { builds, layout } = buildAll(engine, engine.stock);
      let lobes = 0;
      for (const m of builds.Camshaft.movers) {
        if (m.part.name !== "Lobe" || m.kind !== "spin") continue;
        lobes += 1;
        const c = layout.cylinders[m.cyl as number];
        const exhaust = m.exhaust === true;
        const open = exhaust ? Geo.EXHAUST_OPEN : Geo.INTAKE_OPEN;
        const close = exhaust ? Geo.EXHAUST_CLOSE : Geo.INTAKE_CLOSE;
        const peak = c.fire + ((open + close) / 2) * (Math.PI / 180);
        expect(Geo.valveLift(c, peak, exhaust)).toBeCloseTo(1, 9);
        const home = builds.Camshaft.home.get(m.part) as CF;
        state.angles.crank = peak;
        const pointAt = m.pointAt as V3;
        const want = new V3(pointAt.x, pointAt.y, 0).unit;
        expect(Pose.of(layout, m, home, state).upVector.dot(want), engine.id + " lobe at valve").toBeGreaterThan(0.999);
        state.angles.crank = peak + TAU;
        expect(Geo.valveLift(c, peak + TAU, exhaust)).toBeCloseTo(0, 9);
        expect(Pose.of(layout, m, home, state).upVector.dot(want), engine.id + " lobe away").toBeLessThan(-0.999);
        checked += 1;
      }
      expect(lobes, engine.id + " lobes").toBeGreaterThanOrEqual(2 * Geo.cylinderList(layout).length);
    }
    expect(checked).toBeGreaterThan(100);
  });

  it("valves sit on their seats at rest and open along their stems", () => {
    const state = Pose.newState();
    for (const engine of ENGINES.filter((e) => e.architecture !== "Rotary")) {
      const { builds, layout } = buildAll(engine, engine.stock);
      let valves = 0;
      for (const m of builds.Valvetrain.movers) {
        if (m.kind !== "valve" || m.part.name !== "ValveHead") continue;
        valves += 1;
        const c = layout.cylinders[m.cyl];
        const home = builds.Valvetrain.home.get(m.part) as CF;
        const along = home.position.sub(new V3(0, 0, c.z)).dot(c.axis);
        expect(along > layout.deck && along < layout.deck + layout.bore * 0.1, engine.id + " seat").toBe(true);
        const open = m.exhaust ? Geo.EXHAUST_OPEN : Geo.INTAKE_OPEN;
        const close = m.exhaust ? Geo.EXHAUST_CLOSE : Geo.INTAKE_CLOSE;
        state.angles.crank = c.fire + ((open + close) / 2) * (Math.PI / 180);
        const moved = Pose.of(layout, m, home, state).position.sub(home.position);
        expect(moved.magnitude).toBeCloseTo(m.lift, 4);
        expect(moved.dot(c.axis), engine.id + " opens into the cylinder").toBeLessThan(0);
      }
      expect(valves, engine.id + " valve count").toBe(layout.valvesPerCylinder * Geo.cylinderList(layout).length);
    }
  });

  it("rotary rotors orbit inside their housings", () => {
    const state = Pose.newState();
    for (const engine of ENGINES.filter((e) => e.architecture === "Rotary")) {
      const { builds, layout, plan } = buildAll(engine, engine.stock);
      for (let step = 0; step <= 35; step++) {
        state.angles.crank = (step * TAU) / 12;
        for (const m of builds.Pistons.movers) {
          const cf = Pose.of(layout, m, builds.Pistons.home.get(m.part) as CF, state);
          const [lo, hi] = bounds(cf, m.part.size);
          expect(Math.abs(cf.position.x) < plan.housingHalfX && Math.abs(cf.position.y) < plan.housingHalfY, engine.id + " rotor inside").toBe(true);
          expect(hi.z - lo.z).toBeLessThanOrEqual(layout.rotorWidth + 1e-3);
        }
        for (const m of builds.Valvetrain.movers) {
          const p = Pose.of(layout, m, builds.Valvetrain.home.get(m.part) as CF, state).position;
          expect(new V3(p.x, p.y, 0).magnitude, engine.id + " apex seal").toBeLessThanOrEqual(layout.rotorRadius + layout.eccentricity + 1e-4);
        }
      }
    }
  });

  it("turbo arrangements build the right hardware", () => {
    const UNITS: Record<string, number> = { NA: 0, Single: 1, Twin: 2, Compound: 2 };
    const seen = new Set<string>();
    for (const engine of ENGINES) {
      for (const turboId of MB.slotOptions(engine, "Turbo")) {
        const installed = withTurbo(engine, turboId);
        const config = getPart(turboId)?.mods.config as string;
        const { builds, plan } = buildAll(engine, installed);
        const label = `${engine.id} ${turboId}`;
        expect(plan.config, label).toBe(config);
        expect(plan.turbos.length, label).toBe(UNITS[config]);
        const anchors = anchorsOf(builds);
        for (let i = 1; i <= UNITS[config]; i++) {
          for (const a of ["Turbo", "CompIn", "TurbineOut"]) expect(anchors.has(a + i), `${label} ${a}${i}`).toBe(true);
          const spinning = builds.Turbo.movers.filter((m) => m.kind === "spin" && m.source === "turbo" + i).length;
          expect(spinning, `${label} unit ${i} wheels`).toBeGreaterThanOrEqual(2);
        }
        expect(anchors.has("Turbo" + (UNITS[config] + 1)), label + " no extra units").toBe(false);
        if (config === "Compound") {
          const roles = new Set(plan.turbos.map((t) => t.role));
          expect(roles.has("HP") && roles.has("LP"), label).toBe(true);
        } else if (config === "Twin") {
          expect(plan.turbos.every((t) => t.role === "Twin"), label).toBe(true);
        }
        for (const slot of ["Wastegate", "BlowOff", "Intercooler"]) if (builds[slot] && config !== "NA") checkParts(label, builds[slot]);
        seen.add(config);
      }
    }
    expect([...seen].sort()).toEqual(["Compound", "NA", "Single", "Twin"]);
  });

  it("complete builds expose the anchors audio and effects attach to", () => {
    for (const engine of ENGINES) {
      const { builds, plan } = buildAll(engine, engine.stock);
      const a = anchorsOf(builds);
      for (const name of ["ExhaustTip1", "PipeEnd", "Collector1", "Intake", "Fan"]) expect(a.has(name), `${engine.id} ${name}`).toBe(true);
      expect(a.has("Throttle") || a.has("ITB1"), engine.id + " throttle").toBe(true);
      if (plan.config !== "NA") {
        expect(a.has("WastegateVent"), engine.id + " wastegate vent").toBe(true);
        if (engine.fuel !== "Diesel") expect(a.has("Bov"), engine.id + " blow-off valve").toBe(true);
      }
    }
  });

  it("every engine clears its stand, the floor and the mount head", () => {
    const mountFace = WL.MOUNT_FACE_Z;
    const floor = -WL.STAND_HEIGHT;
    const post = WL.STAND_POST_X;
    for (const engine of ENGINES) {
      const variants = [engine.stock, ...MB.slotOptions(engine, "Turbo").map((id) => withTurbo(engine, id))];
      for (const installed of variants) {
        const { builds, layout, plan } = buildAll(engine, installed);
        for (const sb of Object.values(builds)) {
          for (const p of sb.parts) {
            const [lo, hi] = bounds(p.cf, p.size);
            const label = `${engine.id} ${sb.slot}/${p.name}`;
            expect(hi.z, label + " clears the mount face").toBeLessThan(mountFace);
            expect(lo.y, label + " above the floor").toBeGreaterThan(floor - 1e-3);
            const inPost = hi.z > post - 0.35 && lo.y < 0 && Math.abs(p.cf.position.x) < 0.35;
            expect(inPost, label + " clears the stand post").toBe(false);
          }
        }
        const adapter = MB.buildAdapter(layout, plan, mountFace);
        let reach = -Infinity;
        for (const p of adapter.parts) reach = Math.max(reach, bounds(p.cf, p.size)[1].z);
        expect(Math.abs(reach - mountFace), engine.id + " adapter reaches the mount head").toBeLessThan(0.06);
      }
    }
  });

  it("cutaway parts are on the aisle side and internals are flagged", () => {
    for (const engine of ENGINES) {
      const { builds } = buildAll(engine, engine.stock);
      let cut = 0;
      for (const sb of Object.values(builds)) {
        for (const p of sb.parts) {
          if (!p.cut) continue;
          cut += 1;
          expect(p.cf.position.x, `${engine.id} ${p.name} cut part on the aisle side`).toBeGreaterThan(-1e-3);
        }
      }
      expect(cut, engine.id + " has cutaway parts").toBeGreaterThan(0);
      for (const slot of ["Crankshaft", "ConnectingRods", "Pistons"]) expect(builds[slot].internal, `${engine.id} ${slot}`).toBe(true);
      expect(builds.Muffler.internal).toBe(false);
    }
  });

  it("bolted slots carry fasteners for the install animation", () => {
    const ALWAYS = ["Block", "MainBearings", "Timing", "Lubrication", "IntakeManifold", "AirIntake", "FuelSystem", "Ignition", "ECU", "Cooling", "ExhaustManifold", "ExhaustPiping", "Muffler"];
    for (const engine of ENGINES) {
      const { builds, plan } = buildAll(engine, engine.stock);
      const slots = [...ALWAYS];
      if (engine.architecture !== "Rotary") slots.push("CylinderHead", "Camshaft");
      if (plan.config !== "NA") {
        slots.push("Turbo", "Wastegate", "Intercooler");
        if (builds.BlowOff && builds.BlowOff.parts.length > 0) slots.push("BlowOff");
      }
      for (const slot of slots) {
        const sb = builds[slot];
        expect(sb, `${engine.id} has ${slot}`).toBeDefined();
        expect(sb.fasteners.length, `${engine.id} ${slot} fasteners`).toBeGreaterThanOrEqual(1);
        for (const f of sb.fasteners) {
          expect(f.parts.length > 0 && f.length > 0).toBe(true);
          expect(f.axis.magnitude).toBeCloseTo(1, 4);
        }
      }
    }
  });

  it("paint zones match the slot definitions", () => {
    for (const engine of ENGINES) {
      const { builds } = buildAll(engine, engine.stock);
      for (const slot of SLOTS) {
        const sb = builds[slot.key];
        if (!sb) continue;
        for (const p of sb.parts) if (p.paintZone !== undefined) expect(p.paintZone, `${engine.id} ${slot.key}`).toBe(slot.paintZone);
      }
      expect(builds.Block.parts.some((p) => p.paintZone === "Block"), engine.id + " block is paintable").toBe(true);
    }
  });

  it("the kinematics stay consistent with the simulation's crank angle", () => {
    for (const engine of ENGINES.filter((e) => e.architecture !== "Rotary")) {
      const layout = Geo.layout(engine, derive(engine.id, engine.stock));
      const first = layout.cylinders[1];
      expect(first.fire).toBeCloseTo(0, 9);
      expect(Geo.pistonDistance(layout, first, 0)).toBeCloseTo(layout.crankRadius + layout.rodLength, 9);
    }
  });

  it("rebuild rules follow plumbing and gasket dependencies", () => {
    const stock = ENGINES[0].stock;
    const muffler = MB.slotsToRebuild(stock, { ...stock, Muffler: "muffler_delete" });
    expect(muffler.has("Muffler") && muffler.has("ExhaustPiping") && muffler.has("Cooling")).toBe(true);
    expect(muffler.has("Block")).toBe(false);
    const gasket = MB.slotsToRebuild(stock, { ...stock, HeadGasket: "gasket_mls_studs" });
    expect([...gasket].sort()).toEqual(["CylinderHead", "HeadGasket"]);
    const removed = { ...stock };
    delete removed.Camshaft;
    expect([...MB.slotsToRebuild(stock, removed)]).toEqual(["Camshaft"]);
    expect(MB.slotsToRebuild(stock, { ...stock }).size).toBe(0);
  });
});
