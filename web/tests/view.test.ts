// Engine view, install timeline and assembly animator (ported from the
// original engine_view suite). These run without WebGL: the view builds
// three.js scene objects, which need no renderer.

import { describe, expect, it } from "vitest";
import * as THREE from "three";
import { getEngine } from "../src/data/engines";
import { getPart } from "../src/data/parts";
import { FAST_INSTALL_FACTOR, installTime, paintColor } from "../src/data/progression";
import { AssemblyAnimator, type Job } from "../src/view/assemblyAnimator";
import { exhaustSmoke, steam } from "../src/view/effects";
import { EngineView, MAX_REVS_PER_FRAME, glowAmount, visualRate, type Telemetry } from "../src/view/engineView";
import { benchTop, standCFrame } from "../src/view/garage";
import * as IT from "../src/view/installTimeline";
import { color } from "../src/view/materials";
import { CF, V3 } from "../src/view/math3d";
import { MOUNT_FACE_Z, STAND_HEIGHT, STAND_POST_X } from "../src/view/workshopLayout";
import { frameDistance } from "../src/view/stage";

const TAU = 2 * Math.PI;

function near(a: V3, b: V3, tol = 1e-3): boolean {
  return a.sub(b).magnitude <= tol;
}

function newView(): EngineView {
  return new EngineView(new THREE.Scene(), { mount: standCFrame(), mountFaceZ: MOUNT_FACE_Z, bench: benchTop() });
}

function stock(engineId: string, overrides: Record<string, string | false> = {}): Record<string, string> {
  const engine = getEngine(engineId);
  if (!engine) throw new Error("unknown engine " + engineId);
  const out: Record<string, string> = { ...engine.stock };
  for (const [slot, partId] of Object.entries(overrides)) {
    if (partId === false) delete out[slot];
    else out[slot] = partId;
  }
  return out;
}

function running(rpm: number, extra: Partial<Telemetry> = {}): Telemetry {
  return { rpm, throttle: 0.3, torque: 120, egt: 600, fan: 0.5, turbos: undefined, wastegate: 0, bov: 0, running: true, cranking: false, ...extra };
}

function moverNamed(entry: { movers: { part: { name: string }; mesh: THREE.Mesh }[] }, name: string) {
  return entry.movers.find((m) => m.part.name === name);
}

function meshPosition(mesh: THREE.Object3D): V3 {
  const e = mesh.matrix.elements;
  return new V3(e[12], e[13], e[14]);
}

function meshUp(mesh: THREE.Object3D): V3 {
  const e = mesh.matrix.elements;
  return new V3(e[4], e[5], e[6]).unit;
}

function materialOf(mesh: THREE.Mesh): THREE.MeshStandardMaterial {
  return mesh.material as THREE.MeshStandardMaterial;
}

function isGlowing(m: THREE.MeshStandardMaterial): boolean {
  return m.emissive.getHex() !== 0 && m.emissiveIntensity > 0;
}

describe("engine view", () => {
  it("builds a station and rebuilds only what changed", () => {
    const view = newView();
    const base = stock("i4_t_20");
    view.setBuild("i4_t_20", base);
    expect(view.entries.size).toBe(Object.keys(base).length);
    const before = new Map(view.entries);
    const installed = { ...base, Muffler: "muffler_perf" };
    view.setBuild("i4_t_20", installed);
    expect(view.entries.get("Block")).toBe(before.get("Block"));
    expect(view.entries.get("Pistons")).toBe(before.get("Pistons"));
    expect(view.entries.get("Muffler")).not.toBe(before.get("Muffler"));
    expect(view.entries.get("Muffler")?.build.partId).toBe("muffler_perf");
    expect(before.get("Muffler")?.root.parent).toBeNull();
    // A stroker crank changes the geometry: everything is rebuilt.
    expect(getPart("crank_stroker")).toBeDefined();
    const stroker = { ...installed, Crankshaft: "crank_stroker" };
    const blockBefore = view.entries.get("Block");
    view.setBuild("i4_t_20", stroker);
    expect(view.entries.get("Block")).not.toBe(blockBefore);
    expect(blockBefore?.root.parent).toBeNull();
    // Unknown or misplaced part ids are ignored rather than breaking the model.
    view.setBuild("i4_t_20", { ...stroker, Muffler: "not_a_part", ECU: "muffler_stock" });
    expect(view.entries.has("Muffler")).toBe(false);
    expect(view.entries.has("ECU")).toBe(false);
    // Clearing the build removes the model.
    view.setBuild(undefined);
    expect(view.entries.size).toBe(0);
    expect(view.root.children.length).toBe(0);
    view.dispose();
    expect(view.root.parent).toBeNull();
  });

  it("poses the engine on its stand with the rear face at the mount head", () => {
    const view = newView();
    view.setBuild("i6_na_30", stock("i6_na_30"));
    view.step(1 / 60);
    const mount = standCFrame();
    const block = view.entries.get("Block");
    expect(block).toBeDefined();
    for (const g of block!.groups) {
      // Static groups are merged in engine space: their matrix is the mount.
      expect(near(meshPosition(g.mesh), mount.position, 1e-4)).toBe(true);
    }
    // The adapter reaches the stand's mount head: model +Z maps to the bay's +X where the post stands.
    const adapter = (view as unknown as { adapter: { build: { parts: { name: string; cf: CF }[] } } }).adapter;
    const hub = adapter.build.parts.find((p) => p.name === "AdapterHub");
    expect(hub).toBeDefined();
    const world = mount.mul(hub!.cf).position;
    expect(world.x).toBeCloseTo(STAND_POST_X - 0.6 - 0.05, 1);
    expect(Math.abs(world.y - STAND_HEIGHT)).toBeLessThan(0.02);
    // The exhaust tip points toward the aisle (-Z).
    const tip = view.anchorWorld("ExhaustTip1");
    expect(tip).toBeDefined();
    expect(tip!.lookVector.dot(new V3(0, 0, -1))).toBeGreaterThan(0.9);
    view.dispose();
  });

  it("animates pistons, valves and turbos from telemetry without aliasing", () => {
    const view = newView();
    view.setBuild("i4_t_20", stock("i4_t_20"));
    view.setTelemetry(running(7000, { turbos: [0.8], throttle: 1 }));
    const dt = 1 / 60;
    view.step(dt);
    view.setCutaway(true);
    const crown = moverNamed(view.entries.get("Pistons")!, "Crown");
    expect(crown).toBeDefined();
    const positions: V3[] = [];
    let lastCrank = view.state.angles.crank ?? 0;
    for (let i = 0; i < 90; i++) {
      view.step(dt);
      const crank = view.state.angles.crank ?? 0;
      const advance = (((crank - lastCrank) % (12 * Math.PI)) + 12 * Math.PI) % (12 * Math.PI);
      expect(advance).toBeLessThanOrEqual(MAX_REVS_PER_FRAME * TAU + 1e-6);
      lastCrank = crank;
      positions.push(meshPosition(crown!.mesh));
    }
    let moved = 0;
    for (let i = 1; i < positions.length; i++) moved = Math.max(moved, positions[i].sub(positions[i - 1]).magnitude);
    expect(moved).toBeGreaterThan(0.01);
    const pulley = moverNamed(view.entries.get("Cooling")!, "CrankPulley");
    expect(pulley).toBeDefined();
    const before = meshUp(pulley!.mesh);
    view.step(dt);
    expect(meshUp(pulley!.mesh).dot(before)).toBeLessThan(0.9999);
    expect(view.state.angles.turbo1 ?? 0).not.toBe(0);
    expect(view.state.channels.throttle).toBeCloseTo(1, 1);
    // Low RPM is shown at true speed; the cap only bites at high speed.
    expect(Math.abs(visualRate(10, MAX_REVS_PER_FRAME * 60) - 10)).toBeLessThan(4);
    expect(visualRate(5, 24)).toBeLessThan(visualRate(50, 24));
    view.dispose();
  });

  it("skips hidden internals unless cut away, exploded or highlighted", () => {
    const view = newView();
    view.setBuild("i4_na_20", stock("i4_na_20"));
    view.setTelemetry(running(2000));
    view.step(1 / 60);
    const pistons = view.entries.get("Pistons")!;
    expect(pistons.root.visible).toBe(false);
    view.setCutaway(true);
    view.step(1 / 60);
    expect(pistons.root.visible).toBe(true);
    let cut = 0;
    for (const entry of view.entries.values()) {
      for (const g of entry.groups) {
        if (g.cut) {
          cut++;
          expect(g.mesh.visible).toBe(false);
        }
      }
    }
    expect(cut).toBeGreaterThan(0);
    view.setCutaway(false);
    view.step(1 / 60);
    expect(pistons.root.visible).toBe(false);
    view.setHighlight("Pistons");
    view.step(1 / 60);
    expect(pistons.root.visible).toBe(true);
    view.setHighlight(undefined);
    view.dispose();
  });

  it("explodes the engine into its parts and puts it back together", () => {
    const view = newView();
    view.setBuild("v6_tt_35", stock("v6_tt_35"));
    view.step(1 / 60);
    const entry = view.entries.get("Muffler")!;
    const mesh = entry.groups[0].mesh;
    const home = meshPosition(mesh);
    view.setExploded(true);
    for (let i = 0; i < 180; i++) view.step(1 / 60);
    expect(entry.build.explode.magnitude).toBeGreaterThan(0.5);
    const exploded = standCFrame().mul(CF.at(entry.build.explode)).position;
    expect(near(meshPosition(mesh), exploded, 1e-3)).toBe(true);
    expect(view.entries.get("Pistons")!.root.visible).toBe(true);
    view.setExploded(false);
    for (let i = 0; i < 180; i++) view.step(1 / 60);
    expect(near(meshPosition(mesh), home, 1e-3)).toBe(true);
    view.dispose();
  });

  it("paints zones with a finish and restores natural metal", () => {
    const view = newView();
    view.setBuild("i4_na_20", stock("i4_na_20"), { Block: { color: "Red", finish: "Matte" } });
    const red = color(paintColor("Red"));
    let painted = 0;
    for (const g of view.entries.get("Block")!.groups) {
      if (g.paintZone !== "Block") continue;
      painted++;
      const m = materialOf(g.mesh);
      expect(m.color.equals(red)).toBe(true);
      expect(m.metalness).toBe(0);
      expect(m.roughness).toBeCloseTo(0.6, 5);
    }
    expect(painted).toBeGreaterThan(0);
    view.setPaint({ Block: { color: "Natural", finish: "Gloss" } });
    for (const g of view.entries.get("Block")!.groups) {
      if (g.paintZone !== "Block") continue;
      expect(materialOf(g.mesh).color.equals(color(g.look.color))).toBe(true);
    }
    view.dispose();
  });

  it("exhaust parts glow with exhaust temperature", () => {
    const view = newView();
    view.setBuild("i4_t_20", stock("i4_t_20"));
    view.setTelemetry(running(6000, { egt: 980 }));
    for (let i = 0; i < 240; i++) view.step(1 / 60);
    let glowing = 0;
    let lit = 0;
    for (const entry of view.entries.values()) {
      for (const g of entry.groups) {
        if (!g.glow) continue;
        glowing++;
        if (isGlowing(materialOf(g.mesh))) lit++;
      }
    }
    expect(glowing).toBeGreaterThan(0);
    expect(lit).toBe(glowing);
    expect(view.light.intensity).toBeGreaterThan(1);
    view.setTelemetry(running(800, { egt: 300 }));
    for (let i = 0; i < 600; i++) view.step(1 / 60);
    for (const entry of view.entries.values()) {
      for (const g of entry.groups) if (g.glow) expect(isGlowing(materialOf(g.mesh))).toBe(false);
    }
    expect(glowAmount(400)).toBeCloseTo(0, 9);
    expect(glowAmount(1050)).toBeCloseTo(1, 9);
    view.dispose();
  });

  it("previews a part as a ghost off its seat and anchors move with the build", () => {
    const view = newView();
    view.setBuild("i4_na_20", stock("i4_na_20"));
    expect(view.anchor("ExhaustTip1")).toBeDefined();
    expect(view.anchor("Turbo1")).toBeUndefined();
    view.showGhost("Turbo", "turbo_small", true);
    const ghost = (view as unknown as { ghost?: { transform: CF; groups: { mesh: THREE.Mesh }[] } }).ghost;
    expect(ghost).toBeDefined();
    view.step(0.5);
    expect(ghost!.transform.position.magnitude).toBeGreaterThan(0.2);
    const okMaterial = materialOf(ghost!.groups[0].mesh);
    expect(okMaterial.transparent).toBe(true);
    expect(okMaterial.color.g).toBeGreaterThan(okMaterial.color.r);
    view.showGhost("Turbo", "turbo_small", false);
    const bad = (view as unknown as { ghost: { groups: { mesh: THREE.Mesh }[] } }).ghost;
    const badMaterial = materialOf(bad.groups[0].mesh);
    expect(badMaterial.color.r).toBeGreaterThan(badMaterial.color.g);
    view.clearGhost();
    expect((view as unknown as { ghost?: unknown }).ghost).toBeUndefined();
    expect(view.temporaries.length).toBe(0);
    view.setBuild("i4_na_20", { ...stock("i4_na_20"), Turbo: "turbo_small", ExhaustManifold: "exman_turbo_cast" });
    expect(view.anchor("Turbo1")).toBeDefined();
    expect(view.anchor("Collector1")).toBeDefined();
    view.dispose();
  });

  it("shows a dyno absorber driven off the crank during a pull", () => {
    const view = newView();
    view.setBuild("d4_20", stock("d4_20"));
    view.setDyno(true);
    const dyno = () => (view as unknown as { dyno?: { movers: { part: { name: string }; mesh: THREE.Mesh }[] } }).dyno;
    expect(dyno()).toBeDefined();
    expect(moverNamed(dyno()!, "DriveShaft")).toBeDefined();
    view.setBuild("d4_20", { ...stock("d4_20"), Muffler: "muffler_perf" });
    expect(dyno()).toBeDefined();
    view.setDyno(false);
    expect(dyno()).toBeUndefined();
    view.dispose();
  });

  it("focuses the camera on the engine or one part", () => {
    const view = newView();
    expect(view.focusOf(undefined)).toBeUndefined();
    view.setBuild("v10_na_52", stock("v10_na_52"));
    const all = view.focusOf(undefined)!;
    const muffler = view.focusOf("Muffler")!;
    expect(all.radius).toBeGreaterThan(muffler.radius);
    expect(all.center.sub(standCFrame().position).magnitude).toBeLessThan(all.radius);
    expect(frameDistance(all.radius)).toBeGreaterThanOrEqual(5);
    expect(frameDistance(1000)).toBe(30);
    view.dispose();
  });
});

// ---------------------------------------------------------------------------
// Install timeline
// ---------------------------------------------------------------------------

function infoFor(engineId: string, slot: string, partId?: string): { info: IT.PartInfo; bench: CF } {
  const view = newView();
  view.setBuild(engineId, stock(engineId));
  let sb = view.entries.get(slot)!.build;
  if (partId) sb = (view as unknown as { buildProjected(s: string, p: string): typeof sb }).buildProjected(slot, partId);
  const info = IT.partInfo(sb, view.plan!.scale);
  const bench = view.benchCFrame();
  view.dispose();
  return { info, bench };
}

describe("install timeline", () => {
  it("an install runs from the bench to seated with every bolt torqued", () => {
    const { info, bench } = infoFor("i4_na_20", "CylinderHead");
    expect(info.fasteners.length).toBeGreaterThanOrEqual(8);
    const tl = IT.create("Install", 3.4, bench, info);
    const start = IT.sampleNew(tl, 0);
    const pickup = bench.pointToWorld(IT.PICKUP);
    expect(near(start.transform.position.add(info.center), pickup)).toBe(true);
    const finish = IT.sampleNew(tl, 3.4);
    expect(near(finish.transform.position, V3.zero, 1e-6)).toBe(true);
    for (const cf of finish.fasteners.values()) expect(near(cf.position, V3.zero, 1e-5)).toBe(true);
    // Slides straight in along its approach.
    const slideStart = IT.CARRY_END * 3.4;
    const slideEnd = IT.SLIDE_END * 3.4;
    let last = Infinity;
    for (let k = 0; k <= 10; k++) {
      const p = IT.sampleNew(tl, slideStart + ((slideEnd - slideStart) * k) / 10).transform.position;
      expect(p.cross(info.approach).magnitude).toBeLessThan(1e-4);
      expect(p.magnitude).toBeLessThanOrEqual(last + 1e-6);
      last = p.magnitude;
    }
    // Carried over the engine, not through it.
    let peak = -Infinity;
    for (let k = 0; k <= 20; k++) {
      const p = IT.sampleNew(tl, (IT.CARRY_END * 3.4 * k) / 20).transform.position;
      peak = Math.max(peak, p.y + info.center.y);
    }
    expect(peak).toBeGreaterThan(Math.max(pickup.y, info.center.y + info.approach.y * info.clearance) + 0.5);
  });

  it("bolts run down in torque order with ratchet clicks and a torque click each", () => {
    const { info, bench } = infoFor("v6_tt_35", "CylinderHead");
    const n = info.fasteners.length;
    for (const duration of [3.4, 3.4 * FAST_INSTALL_FACTOR]) {
      const tl = IT.create("Install", duration, bench, info);
      let placeAt: number | undefined;
      let seatAt: number | undefined;
      let lastTorque = -1;
      let torques = 0;
      const ratchets = new Map<number, number>();
      for (const e of tl.events) {
        expect(e.time).toBeGreaterThanOrEqual(0);
        expect(e.time).toBeLessThanOrEqual(duration + 1e-9);
        if (e.kind === "place") placeAt = e.time;
        else if (e.kind === "seat") seatAt = e.time;
        else if (e.kind === "ratchet") {
          expect(placeAt).toBeDefined();
          expect(e.time).toBeGreaterThanOrEqual(placeAt!);
          expect(e.fastener!).toBeGreaterThan(lastTorque);
          ratchets.set(e.fastener!, (ratchets.get(e.fastener!) ?? 0) + 1);
        } else if (e.kind === "torque") {
          expect(e.fastener).toBe(torques);
          torques++;
          lastTorque = e.fastener!;
        }
      }
      expect(torques).toBe(n);
      for (let i = 0; i < n; i++) expect(ratchets.get(i) ?? 0).toBeGreaterThanOrEqual(1);
      expect(seatAt).toBeGreaterThan(placeAt!);
      // The last bolt is still out early on.
      const early = IT.sampleNew(tl, placeAt! + 1e-3).fasteners.get(n - 1);
      expect(early).toBeDefined();
      expect(early!.position.magnitude).toBeGreaterThan(1e-3);
    }
  });

  it("events are delivered exactly once across frames", () => {
    const { info, bench } = infoFor("i4_na_20", "ExhaustManifold");
    const tl = IT.create("Install", 4.1, bench, info, info);
    let seen = 0;
    let t0 = 0;
    for (let frame = 1; frame <= 400; frame++) {
      const t1 = Math.min(frame / 90, 4.1);
      seen += IT.eventsBetween(tl, t0, t1).length;
      t0 = t1;
    }
    const atZero = tl.events.filter((e) => e.time <= 0).length;
    expect(seen + atZero).toBe(tl.events.length);
  });

  it("a removal loosens bolts in reverse order and carries the part away", () => {
    const { info, bench } = infoFor("i4_na_20", "IntakeManifold");
    const tl = IT.create("Remove", 1.4, bench, undefined, info);
    const order = tl.events.filter((e) => e.kind === "loosen").map((e) => e.fastener!);
    expect(order.length).toBe(info.fasteners.length);
    for (let i = 1; i < order.length; i++) expect(order[i]).toBeLessThan(order[i - 1]);
    expect(near(IT.sampleOld(tl, 0).transform.position, V3.zero, 1e-6)).toBe(true);
    expect(IT.sampleOld(tl, 1.4).visible).toBe(false);
    expect(tl.events[tl.events.length - 1].kind).toBe("remove");
  });

  it("a swap takes the old part off before the new one goes on", () => {
    const { info: oldInfo, bench } = infoFor("i4_na_20", "Muffler");
    const { info: newInfo } = infoFor("i4_na_20", "Muffler", "muffler_perf");
    const d = installTime("Muffler", false) + installTime("Muffler", false, true);
    const tl = IT.create("Install", d, bench, newInfo, oldInfo);
    expect(tl.removeTime).toBeCloseTo(installTime("Muffler", false, true), 6);
    const mid = tl.removeTime * 0.5;
    const waiting = IT.sampleNew(tl, mid);
    expect(near(waiting.transform.position.add(newInfo.center), bench.pointToWorld(IT.PICKUP))).toBe(true);
    expect(IT.sampleOld(tl, mid).visible).toBe(true);
    expect(IT.sampleOld(tl, tl.removeTime + 0.01).visible).toBe(false);
  });
});

// ---------------------------------------------------------------------------
// Assembly animator
// ---------------------------------------------------------------------------

function job(action: "Install" | "Remove", slot: string, partId: string, replacing: string | undefined, startedAt: number, duration: number): Job {
  return { action, slot, partId, replacing, startedAt, endsAt: startedAt + duration, duration };
}

describe("assembly animator", () => {
  it("animates an install and hands over to the rebuilt slot", () => {
    const view = newView();
    const installed = stock("i4_na_20", { Muffler: false });
    view.setBuild("i4_na_20", installed);
    const animator = new AssemblyAnimator(view);
    const kinds = new Map<string, number>();
    animator.onEvent((kind) => kinds.set(kind, (kinds.get(kind) ?? 0) + 1));
    animator.setJob(job("Install", "Muffler", "muffler_stock", undefined, 100, 1.8));
    expect(view.temporaries.length).toBe(1);
    for (let k = 0; k <= 120; k++) {
      animator.step(100 + k / 60);
      view.step(1 / 60);
    }
    for (const kind of ["place", "ratchet", "torque", "flash"]) expect(kinds.get(kind) ?? 0).toBeGreaterThan(0);
    // Job over but the build has not changed yet: keep showing it.
    expect(view.temporaries.length).toBe(1);
    expect(near(view.temporaries[0].transform.position, V3.zero, 1e-6)).toBe(true);
    view.setBuild("i4_na_20", { ...installed, Muffler: "muffler_stock" });
    animator.buildChanged();
    expect(view.temporaries.length).toBe(0);
    expect(animator.current()).toBeUndefined();
    animator.dispose();
    view.dispose();
  });

  it("a cancelled swap puts the old part back", () => {
    const view = newView();
    view.setBuild("i4_na_20", stock("i4_na_20"));
    const animator = new AssemblyAnimator(view);
    animator.setJob(job("Install", "Muffler", "muffler_perf", "muffler_stock", 50, 2.8));
    for (let k = 0; k <= 80; k++) {
      animator.step(50 + k / 60);
      view.step(1 / 60);
    }
    const old = view.entries.get("Muffler")!;
    expect(old.visible).toBe(false);
    animator.setJob(undefined);
    expect(old.visible).toBe(true);
    expect(near(old.transform.position, V3.zero, 1e-9)).toBe(true);
    expect(view.temporaries.length).toBe(0);
    animator.dispose();
    view.dispose();
  });

  it("a removal job takes the part off and the rebuilt view drops it", () => {
    const view = newView();
    const installed = stock("i4_na_20");
    view.setBuild("i4_na_20", installed);
    const animator = new AssemblyAnimator(view);
    animator.setJob(job("Remove", "ECU", "ecu_stock", undefined, 10, 0.9));
    for (let k = 0; k <= 70; k++) animator.step(10 + k / 60);
    expect(view.entries.get("ECU")!.visible).toBe(false);
    const without = { ...installed };
    delete without.ECU;
    view.setBuild("i4_na_20", without);
    animator.step(11.2);
    expect(animator.current()).toBeUndefined();
    expect(view.entries.has("ECU")).toBe(false);
    animator.dispose();
    view.dispose();
  });

  it("joining mid-job skips the sounds of what already happened", () => {
    const view = newView();
    view.setBuild("i4_na_20", stock("i4_na_20", { Muffler: false }));
    const animator = new AssemblyAnimator(view);
    let fired = 0;
    animator.onEvent(() => fired++);
    animator.setJob(job("Install", "Muffler", "muffler_stock", undefined, 0, 1.8));
    animator.step(1.7);
    expect(fired).toBe(0);
    animator.step(1.8);
    expect(fired).toBeGreaterThanOrEqual(1);
    animator.dispose();
    view.dispose();
  });

  it("a refused job is dropped after the hand-off timeout", () => {
    const view = newView();
    view.setBuild("i4_na_20", stock("i4_na_20", { Muffler: false }));
    const animator = new AssemblyAnimator(view);
    animator.setJob(job("Install", "Muffler", "muffler_stock", undefined, 0, 1.8));
    animator.step(1.9);
    expect(animator.current()).toBeDefined();
    animator.step(1.9 + 3.1);
    expect(animator.current()).toBeUndefined();
    expect(view.temporaries.length).toBe(0);
    animator.dispose();
    view.dispose();
  });
});

// ---------------------------------------------------------------------------
// Effects
// ---------------------------------------------------------------------------

describe("effects", () => {
  it("smoke follows the mixture", () => {
    const base = { running: true, rpm: 3000, loadFraction: 0.8, coolant: 85 };
    expect(exhaustSmoke({ ...base, lambda: 1.6 }, true)[0]).toBe(0);
    const [rich, rgb] = exhaustSmoke({ ...base, lambda: 1.1 }, true);
    expect(rich).toBeGreaterThan(0.1);
    expect(rgb[0]).toBeLessThan(60);
    expect(exhaustSmoke({ ...base, lambda: 0.95 }, false)[0]).toBe(0);
    expect(exhaustSmoke({ ...base, lambda: 0.7 }, false)[0]).toBeGreaterThan(0.1);
    const [cold, white] = exhaustSmoke({ ...base, lambda: 1, coolant: 20 }, false);
    expect(cold).toBeGreaterThan(0);
    expect(white[0]).toBeGreaterThan(200);
    expect(exhaustSmoke({ ...base, running: false, lambda: 0.6 }, false)[0]).toBe(0);
    expect(steam({ coolant: 100 })).toBe(0);
    expect(steam({ coolant: 126 })).toBe(1);
  });
});
