// One engine on its stand. Builds the procedural model of a build with
// three.js, keeps it in sync with the installed parts (rebuilding only what
// changed), animates it from the engine's telemetry and provides the
// inspection views: exploded, cutaway, highlight and the ghost preview of a
// part before it is installed. Anchors (exhaust tips, intake mouth,
// turbos...) are exposed for audio and effects.
//
// World frame of a part:
//   mount * rock * offset(slot) * fastener transform * pose(part)
// with pose the engine-local frame (Pose.of for moving parts) and offset the
// exploded-view offset times any transform the install animation sets.
//
// Static parts of a slot are merged into one mesh per look (and per
// fastener, so bolts can still spin in during an install); moving parts are
// meshes of their own.

import * as THREE from "three";
import { mergeGeometries } from "three/examples/jsm/utils/BufferGeometryUtils.js";
import { getEngine, type EngineDef } from "../data/engines";
import { getPart } from "../data/parts";
import { paintColor } from "../data/progression";
import { derive } from "../sim/buildModel";
import type { Snapshot } from "../sim/engineSimulation";
import { clamp } from "../util/math";
import * as Geo from "./engineGeometry";
import type { Layout } from "./engineGeometry";
import { materialFor, color as toColor, lerpRGB } from "./materials";
import { CF, V3 } from "./math3d";
import * as MB from "./modelBuilder";
import * as P from "./parts";
import type { Look, Mover, PartSpec, RGB, SlotBuild } from "./parts";
import * as Plan from "./plan";
import type { PlanData } from "./plan";
import * as Pose from "./pose";

export interface Telemetry {
  rpm: number;
  throttle: number;
  /** Nm */
  torque: number;
  /** deg C */
  egt: number;
  /** 0..1 */
  fan: number;
  /** Shaft speed, fraction of each unit's maximum. */
  turbos?: number[];
  wastegate: number;
  bov: number;
  running: boolean;
  cranking: boolean;
}

export function blankTelemetry(): Telemetry {
  return { rpm: 0, throttle: 0, torque: 0, egt: 20, fan: 0, turbos: undefined, wastegate: 0, bov: 0, running: false, cranking: false };
}

export function fromSnapshot(snap: Snapshot | undefined): Telemetry {
  if (!snap) return blankTelemetry();
  return {
    rpm: snap.rpm || 0,
    throttle: snap.throttle || 0,
    torque: snap.torque || 0,
    egt: snap.egt ?? 20,
    fan: snap.fan || 0,
    turbos: snap.turbos,
    wastegate: snap.wastegate ?? 0,
    bov: snap.bov ?? 0,
    running: snap.running === true,
    cranking: snap.cranking === true,
  };
}

export interface PaintChoice {
  color: string;
  finish: string;
}

interface Group {
  mesh: THREE.Mesh;
  look: Look;
  fastener: number;
  cut: boolean;
  glow: boolean;
  paintZone?: string;
  overlay?: THREE.Mesh;
}

interface MoverMesh {
  mover: Mover;
  part: PartSpec;
  mesh: THREE.Mesh;
  overlay?: THREE.Mesh;
}

interface LabelMesh {
  mesh: THREE.Mesh;
  /** Engine-local frame of the label plane (scale in `size`). */
  home: CF;
  size: V3;
  fastener: number;
  cut: boolean;
}

export interface Entry {
  slot: string;
  build: SlotBuild;
  root: THREE.Group;
  groups: Group[];
  movers: MoverMesh[];
  labels: LabelMesh[];
  fastenerTransforms: Map<number, CF>;
  transform: CF;
  visible: boolean;
  temporary: boolean;
  ghost: boolean;
  shown: boolean;
}

export interface ViewOptions {
  /** Engine origin (crank centreline) in the world. */
  mount: CF;
  /** Stand mount head face, engine model space. */
  mountFaceZ: number;
  /** Workbench top in the world (install animation). */
  bench?: CF;
}

/** Visual crank speed limit in revolutions per frame (faster rotation aliases). */
export const MAX_REVS_PER_FRAME = 0.4;
/** Turbo and fan wheels alias far sooner (six blades). */
export const WHEEL_REVS_PER_FRAME = 0.07;
export const SLOW_MOTION = 0.05;

const GHOST_OK: RGB = [80, 220, 120];
const GHOST_BAD: RGB = [235, 70, 60];
const HIGHLIGHT: RGB = [255, 196, 60];
const FLASH: RGB = [120, 255, 160];

function approach(current: number, target: number, dt: number, tau: number): number {
  return current + (target - current) * (1 - Math.exp(-dt / tau));
}

/**
 * Compresses a rotation speed (rev/s) so it never exceeds `cap` (rev/s)
 * while keeping slow speeds exact and the mapping monotonic.
 */
export function visualRate(revsPerSecond: number, cap: number): number {
  if (cap <= 0) return 0;
  const sign = revsPerSecond < 0 ? -1 : 1;
  return sign * cap * (1 - Math.exp(-Math.abs(revsPerSecond) / cap));
}

/** 0 below 520 C, 1 at 1050 C (manifolds visibly glow from about 550 C). */
export function glowAmount(egt: number): number {
  return clamp((egt - 520) / 530, 0, 1);
}

/** Exhaust glow colour for an amount 0..1 (dull red to yellow-orange). */
export function glowColor(amount: number): RGB {
  const dull: RGB = [120, 24, 10];
  const hot: RGB = [255, 120, 30];
  const white: RGB = [255, 200, 120];
  if (amount < 0.6) return lerpRGB(dull, hot, amount / 0.6);
  return lerpRGB(hot, white, (amount - 0.6) / 0.4);
}

/** Relative cam duration for the valve animation: hotter cams hold the valves open longer. */
function camDuration(installed: Record<string, string>): number {
  const cam = getPart(installed.Camshaft);
  const shift = cam?.mods.rpmShift;
  return typeof shift === "number" ? 1 + shift / 6500 : 1;
}

// ---------------------------------------------------------------------------
// Geometry
// ---------------------------------------------------------------------------

const unitGeometry = new Map<string, THREE.BufferGeometry>();

function segmentsFor(diameter: number): number {
  return diameter > 0.4 ? 28 : diameter > 0.12 ? 18 : 10;
}

/** Roblox-style wedge: full height at the back (+Z) face, sloping down to the front (-Z). */
function wedgeGeometry(): THREE.BufferGeometry {
  const g = new THREE.BufferGeometry();
  const h = 0.5;
  // Vertices per face so normals are flat.
  const A = [-h, -h, -h]; // bottom front
  const B = [-h, -h, h]; // bottom back
  const C = [-h, h, h]; // top back
  const positions: number[] = [];
  const normals: number[] = [];
  const uvs: number[] = [];
  const indices: number[] = [];
  const face = (verts: number[][], normal: number[], uv: number[][]): void => {
    const base = positions.length / 3;
    verts.forEach((v, i) => {
      positions.push(v[0], v[1], v[2]);
      normals.push(normal[0], normal[1], normal[2]);
      uvs.push(uv[i][0], uv[i][1]);
    });
    for (let i = 1; i < verts.length - 1; i++) indices.push(base, base + i, base + i + 1);
  };
  const right = (v: number[]): number[] => [h, v[1], v[2]];
  const s = Math.SQRT1_2;
  // -X and +X triangles.
  face([A, C, B], [-1, 0, 0], [[0, 0], [1, 1], [1, 0]]);
  face([right(A), right(B), right(C)], [1, 0, 0], [[1, 0], [0, 0], [0, 1]]);
  // Bottom.
  face([A, B, right(B), right(A)], [0, -1, 0], [[0, 0], [0, 1], [1, 1], [1, 0]]);
  // Back (+Z).
  face([B, C, right(C), right(B)], [0, 0, 1], [[0, 0], [0, 1], [1, 1], [1, 0]]);
  // Slope (faces up and to the front).
  face([A, right(A), right(C), C], [0, s, -s], [[0, 0], [1, 0], [1, 1], [0, 1]]);
  g.setAttribute("position", new THREE.Float32BufferAttribute(positions, 3));
  g.setAttribute("normal", new THREE.Float32BufferAttribute(normals, 3));
  g.setAttribute("uv", new THREE.Float32BufferAttribute(uvs, 2));
  g.setIndex(indices);
  return g;
}

/** Shared unit geometry for a part (scaled by the part size in its matrix). */
function unitFor(part: PartSpec): THREE.BufferGeometry {
  let k: string = part.shape;
  let segs = 0;
  if (part.shape === "Cylinder") {
    segs = segmentsFor(part.size.y);
    k += segs;
  } else if (part.shape === "Ball") {
    segs = segmentsFor(part.size.x);
    k += segs;
  }
  const hit = unitGeometry.get(k);
  if (hit) return hit;
  let g: THREE.BufferGeometry;
  switch (part.shape) {
    case "Block":
      g = new THREE.BoxGeometry(1, 1, 1);
      break;
    case "Cylinder":
      // three.js cylinders run along Y; Roblox cylinders along X.
      g = new THREE.CylinderGeometry(0.5, 0.5, 1, segs, 1);
      g.rotateZ(-Math.PI / 2);
      break;
    case "Ball":
      g = new THREE.SphereGeometry(0.5, segs, Math.max(6, Math.round(segs * 0.6)));
      break;
    default:
      g = wedgeGeometry();
  }
  unitGeometry.set(k, g);
  return g;
}

const tmpArray = new Array<number>(16);
function setMatrix(obj: THREE.Object3D, cf: CF, scale?: V3): void {
  cf.toArray(tmpArray, scale);
  obj.matrix.fromArray(tmpArray);
  obj.matrixWorldNeedsUpdate = true;
}

function lookKey(look: Look): string {
  return `${look.color.join(",")}|${look.material}|${look.reflectance ?? 0}|${look.transparency ?? 0}`;
}

// ---------------------------------------------------------------------------
// Labels
// ---------------------------------------------------------------------------

function labelTexture(text: string, rgb: RGB, aspect: number): THREE.Texture | null {
  if (typeof document === "undefined") return null;
  const width = 512;
  const height = Math.round(clamp(width / Math.max(aspect, 0.1), 32, 512));
  const c = document.createElement("canvas");
  c.width = width;
  c.height = height;
  const ctx = c.getContext("2d");
  if (!ctx) return null;
  ctx.clearRect(0, 0, width, height);
  let size = height * 0.8;
  ctx.font = `900 ${size}px system-ui, sans-serif`;
  const w = ctx.measureText(text).width;
  if (w > width * 0.94) {
    size *= (width * 0.94) / w;
    ctx.font = `900 ${size}px system-ui, sans-serif`;
  }
  ctx.fillStyle = `rgb(${rgb[0]},${rgb[1]},${rgb[2]})`;
  ctx.textAlign = "center";
  ctx.textBaseline = "middle";
  ctx.fillText(text, width / 2, height / 2);
  const tex = new THREE.CanvasTexture(c);
  tex.colorSpace = THREE.SRGBColorSpace;
  tex.anisotropy = 4;
  return tex;
}

const planeGeometry = new THREE.PlaneGeometry(1, 1);

function makeLabel(part: PartSpec, home: CF): LabelMesh | undefined {
  const label = part.label;
  if (!label) return undefined;
  const s = part.size;
  // Plane faces +Z; turn it onto the part's +X (Right) or +Y (Top) face.
  const onRight = label.face === "Right";
  const local = onRight
    ? CF.at(s.x / 2 + 0.003, 0, 0).mul(CF.angles(0, Math.PI / 2, 0))
    : CF.at(0, s.y / 2 + 0.003, 0).mul(CF.angles(-Math.PI / 2, 0, 0));
  const size = onRight ? new V3(s.z, s.y, 1) : new V3(s.x, s.z, 1);
  const tex = labelTexture(label.text, label.color, size.x / size.y);
  if (!tex) return undefined;
  const material = new THREE.MeshStandardMaterial({ map: tex, transparent: true, roughness: 0.6, metalness: 0, depthWrite: false });
  const mesh = new THREE.Mesh(planeGeometry, material);
  mesh.matrixAutoUpdate = false;
  mesh.renderOrder = 2;
  return { mesh, home: home.mul(local), size, fastener: -1, cut: part.cut };
}

// ---------------------------------------------------------------------------
// The view
// ---------------------------------------------------------------------------

export class EngineView {
  readonly scene: THREE.Scene;
  readonly options: ViewOptions;
  readonly root = new THREE.Group();
  mount: CF;
  engine?: EngineDef;
  installed: Record<string, string> = {};
  paint: Record<string, PaintChoice> = {};
  layout?: Layout;
  plan?: PlanData;
  geometryKey = "";
  readonly entries = new Map<string, Entry>();
  readonly temporaries: Entry[] = [];
  private adapter?: Entry;
  torqueRef = 250;
  readonly state = Pose.newState();
  private target: Telemetry = blankTelemetry();
  readonly smooth: Telemetry = blankTelemetry();
  rock = CF.identity;
  explode = 0;
  private explodeTarget = 0;
  private cutaway = false;
  private readonly autoCut = new Set<string>();
  private reveal = new Set<string>();
  slowMotion = false;
  private glowLevel = -1;
  private glowTimer = 0;
  readonly light: THREE.PointLight;
  private highlightSlot?: string;
  private highlightColor: RGB = HIGHLIGHT;
  private highlightOpacity = 0.28;
  private flashTime = 0;
  private overlayMaterial = new THREE.MeshBasicMaterial({
    color: toColor(HIGHLIGHT),
    transparent: true,
    opacity: 0.28,
    depthTest: false,
    depthWrite: false,
  });
  private ghost?: Entry;
  private ghostClock = 0;
  private dyno?: Entry;
  private dynoWanted = false;
  anchors: Record<string, CF> = {};
  private rebuiltListeners = new Set<() => void>();
  private destroyed = false;

  constructor(scene: THREE.Scene, options: ViewOptions) {
    this.scene = scene;
    this.options = options;
    this.mount = options.mount;
    this.root.name = "EngineView";
    this.root.matrixAutoUpdate = false;
    scene.add(this.root);
    this.light = new THREE.PointLight(0xff7828, 0, 7, 2);
    this.light.castShadow = false;
    scene.add(this.light);
  }

  onRebuilt(fn: () => void): () => void {
    this.rebuiltListeners.add(fn);
    return () => this.rebuiltListeners.delete(fn);
  }

  // ----- entries ---------------------------------------------------------------

  private makeEntry(slot: string, sb: SlotBuild, temporary: boolean, ghost?: RGB): Entry {
    const root = new THREE.Group();
    root.name = slot;
    root.matrixAutoUpdate = false;
    const moving = new Set<PartSpec>(sb.movers.map((m) => m.part));
    const fastenerOf = new Map<PartSpec, number>();
    sb.fasteners.forEach((f, i) => f.parts.forEach((p) => fastenerOf.set(p, i)));
    const ghostMaterial = ghost
      ? new THREE.MeshStandardMaterial({
          color: toColor(ghost),
          emissive: toColor(ghost),
          emissiveIntensity: 0.6,
          transparent: true,
          opacity: 0.42,
          depthWrite: false,
          roughness: 0.4,
        })
      : undefined;

    // Static parts: merged per (look, paint zone, glow, cut, fastener, shadow).
    const buckets = new Map<string, { parts: PartSpec[]; fastener: number; look: Look; cut: boolean; glow: boolean; zone?: string; shadow: boolean }>();
    for (const part of sb.parts) {
      if (moving.has(part)) continue;
      const fastener = fastenerOf.get(part) ?? -1;
      const k = [lookKey(part.look), part.transparency, part.paintZone ?? "", part.glow ? 1 : 0, part.cut ? 1 : 0, fastener, part.castShadow ? 1 : 0].join("#");
      let bucket = buckets.get(k);
      if (!bucket) {
        bucket = { parts: [], fastener, look: { ...part.look, transparency: part.transparency }, cut: part.cut, glow: part.glow, zone: part.paintZone, shadow: part.castShadow };
        buckets.set(k, bucket);
      }
      bucket.parts.push(part);
    }
    const groups: Group[] = [];
    const m4 = new THREE.Matrix4();
    for (const bucket of buckets.values()) {
      const pieces: THREE.BufferGeometry[] = [];
      for (const part of bucket.parts) {
        const g = unitFor(part).clone();
        (sb.home.get(part) as CF).toArray(tmpArray, part.size);
        g.applyMatrix4(m4.fromArray(tmpArray));
        pieces.push(g);
      }
      const merged = pieces.length === 1 ? pieces[0] : mergeGeometries(pieces, false);
      if (pieces.length > 1) for (const g of pieces) g.dispose();
      if (!merged) continue;
      merged.computeBoundingSphere();
      const mesh = new THREE.Mesh(merged, ghostMaterial ?? materialFor(bucket.look));
      mesh.matrixAutoUpdate = false;
      mesh.castShadow = !ghost && bucket.shadow;
      mesh.receiveShadow = !ghost;
      root.add(mesh);
      groups.push({ mesh, look: bucket.look, fastener: bucket.fastener, cut: bucket.cut, glow: bucket.glow, paintZone: bucket.zone });
    }

    // Moving parts.
    const movers: MoverMesh[] = [];
    for (const mover of sb.movers) {
      const part = mover.part;
      const mesh = new THREE.Mesh(unitFor(part), ghostMaterial ?? materialFor({ ...part.look, transparency: part.transparency }));
      mesh.matrixAutoUpdate = false;
      mesh.castShadow = !ghost && part.castShadow;
      mesh.receiveShadow = !ghost;
      root.add(mesh);
      movers.push({ mover, part, mesh });
    }

    // Text plates.
    const labels: LabelMesh[] = [];
    if (!ghost) {
      for (const part of sb.parts) {
        const label = makeLabel(part, sb.home.get(part) as CF);
        if (label) {
          label.fastener = fastenerOf.get(part) ?? -1;
          root.add(label.mesh);
          labels.push(label);
        }
      }
    }
    const entry: Entry = {
      slot,
      build: sb,
      root,
      groups,
      movers,
      labels,
      fastenerTransforms: new Map(),
      transform: CF.identity,
      visible: true,
      temporary,
      ghost: ghost !== undefined,
      shown: false,
    };
    if (ghostMaterial) {
      // Ghost materials are per entry: dispose with it.
      root.userData.ownMaterial = ghostMaterial;
    }
    return entry;
  }

  private destroyEntry(entry: Entry): void {
    this.root.remove(entry.root);
    for (const g of entry.groups) {
      g.mesh.geometry.dispose();
      if (g.overlay) this.root.remove(g.overlay);
    }
    for (const m of entry.movers) if (m.overlay) this.root.remove(m.overlay);
    for (const l of entry.labels) {
      const mat = l.mesh.material as THREE.MeshStandardMaterial;
      mat.map?.dispose();
      mat.dispose();
    }
    const own = entry.root.userData.ownMaterial as THREE.Material | undefined;
    own?.dispose();
  }

  private clearAll(): void {
    for (const entry of this.entries.values()) this.destroyEntry(entry);
    this.entries.clear();
    if (this.adapter) {
      this.destroyEntry(this.adapter);
      this.adapter = undefined;
    }
    this.clearGhost();
    if (this.dyno) {
      this.removeTemporary(this.dyno);
      this.dyno = undefined;
    }
  }

  private showEntry(entry: Entry): void {
    if (!entry.shown) {
      this.root.add(entry.root);
      entry.shown = true;
    }
  }

  // ----- build sync ------------------------------------------------------------

  /** Shows a build (or nothing). Only known parts in their own slots are used. */
  setBuild(engineId: string | undefined, installed?: Record<string, string>, paint?: Record<string, PaintChoice>): void {
    const engine = engineId ? getEngine(engineId) : undefined;
    if (!engine) {
      this.clearAll();
      this.engine = undefined;
      this.installed = {};
      this.layout = undefined;
      this.plan = undefined;
      this.geometryKey = "";
      this.anchors = {};
      for (const fn of this.rebuiltListeners) fn();
      return;
    }
    const wanted: Record<string, string> = {};
    for (const [slot, partId] of Object.entries(installed ?? {})) {
      const part = getPart(partId);
      if (part && part.slot === slot) wanted[slot] = partId;
    }
    const spec = derive(engine.id, wanted);
    const layout = Geo.layout(engine, spec);
    const key = MB.geometryKey(layout);
    const full = key !== this.geometryKey || this.engine !== engine;
    let rebuild: Set<string>;
    if (full) {
      this.clearAll();
      rebuild = new Set(Object.keys(wanted));
    } else {
      rebuild = MB.slotsToRebuild(this.installed, wanted);
    }
    this.engine = engine;
    this.layout = layout;
    // Reference for the torque-reaction roll: a strong engine of this size.
    this.torqueRef = Math.max(60, 140 * (spec.displacement || 2));
    this.geometryKey = key;
    this.installed = wanted;
    const plan = Plan.compute(layout, wanted);
    this.plan = plan;
    this.state.camDuration = camDuration(wanted);
    for (const slot of rebuild) {
      const old = this.entries.get(slot);
      if (old) {
        this.destroyEntry(old);
        this.entries.delete(slot);
      }
      const partId = wanted[slot];
      if (partId) {
        const sb = MB.buildSlot(engine, layout, plan, wanted, slot, partId);
        const entry = this.makeEntry(slot, sb, false);
        this.showEntry(entry);
        this.entries.set(slot, entry);
      }
    }
    if (full) {
      const sb = MB.buildAdapter(layout, plan, this.options.mountFaceZ);
      this.adapter = this.makeEntry("StandAdapter", sb, false);
      this.showEntry(this.adapter);
    }
    if (this.dynoWanted && !this.dyno) this.setDyno(true);
    this.setPaint(paint ?? {});
    this.refreshAnchors();
    this.refreshCutaway();
    this.glowLevel = -1;
    if (this.highlightSlot && !this.entries.has(this.highlightSlot)) this.setHighlight(undefined);
    else if (this.highlightSlot) this.setHighlight(this.highlightSlot, this.highlightColor);
    for (const fn of this.rebuiltListeners) fn();
  }

  private refreshAnchors(): void {
    const anchors: Record<string, CF> = {};
    for (const entry of this.entries.values()) Object.assign(anchors, entry.build.anchors);
    this.anchors = anchors;
  }

  /** Engine-local frame of a named anchor (undefined when no installed part provides it). */
  anchor(name: string): CF | undefined {
    return this.anchors[name];
  }

  anchorWorld(name: string): CF | undefined {
    const cf = this.anchors[name];
    return cf ? this.mount.mul(this.rock).mul(cf) : undefined;
  }

  // ----- paint and glow ------------------------------------------------------------

  /** Look a part shows now: paint over its zone, exhaust glow over hot parts. */
  private currentLook(base: Look, zone: string | undefined, glow: boolean): [Look, number, RGB | undefined] {
    let look = base;
    if (zone) {
      const choice = this.paint[zone];
      if (choice && choice.color && choice.color !== "Natural") {
        const finish = Object.prototype.hasOwnProperty.call(P.PAINT_FINISH, choice.finish) ? P.PAINT_FINISH[choice.finish] : P.PAINT_FINISH.Gloss;
        look = { color: paintColor(choice.color), material: finish.material, reflectance: finish.reflectance, transparency: base.transparency };
      }
    }
    const amount = this.glowLevel;
    if (glow && amount > 0) {
      const c = glowColor(amount);
      const tinted = lerpRGB(look.color, c, Math.min(1, amount * 1.4)).map((x) => Math.round(x)) as unknown as RGB;
      look = { ...look, color: tinted };
      if (amount > 0.45) return [look, amount, c];
    }
    return [look, 0, undefined];
  }

  private applyLooks(entry: Entry): void {
    if (entry.ghost) return;
    for (const g of entry.groups) {
      if (!g.paintZone && !g.glow) continue;
      const [look, emissive, emissiveColor] = this.currentLook(g.look, g.paintZone, g.glow);
      g.mesh.material = materialFor(look, { emissive, emissiveColor });
    }
    for (const m of entry.movers) {
      const p = m.part;
      if (!p.paintZone && !p.glow) continue;
      const [look, emissive, emissiveColor] = this.currentLook({ ...p.look, transparency: p.transparency }, p.paintZone, p.glow);
      m.mesh.material = materialFor(look, { emissive, emissiveColor });
    }
  }

  /** paint: { [zone]: { color: paint id, finish: finish name } } */
  setPaint(paint: Record<string, PaintChoice>): void {
    this.paint = paint;
    for (const entry of this.entries.values()) this.applyLooks(entry);
  }

  private applyGlow(amount: number): void {
    this.glowLevel = Math.round(amount * 50) / 50;
    for (const entry of this.entries.values()) this.applyLooks(entry);
    for (const entry of this.temporaries) this.applyLooks(entry);
    this.light.intensity = amount * 9;
  }

  // ----- views ----------------------------------------------------------------------

  setExploded(on: boolean): void {
    this.explodeTarget = on ? 1 : 0;
  }

  isExploded(): boolean {
    return this.explodeTarget > 0;
  }

  setCutaway(on: boolean): void {
    this.cutaway = on;
    this.refreshCutaway();
  }

  /** Temporary cutaway requested by e.g. the install of an internal part. */
  setAutoCut(key: string, on: boolean): void {
    if (on) this.autoCut.add(key);
    else this.autoCut.delete(key);
    this.refreshCutaway();
  }

  isCut(): boolean {
    return this.cutaway || this.autoCut.size > 0;
  }

  isCutaway(): boolean {
    return this.cutaway;
  }

  private refreshCutaway(): void {
    const cut = this.isCut();
    const apply = (entry: Entry): void => {
      for (const g of entry.groups) if (g.cut) g.mesh.visible = !cut;
      for (const m of entry.movers) if (m.part.cut) m.mesh.visible = !cut;
      for (const l of entry.labels) if (l.cut) l.mesh.visible = !cut;
    };
    for (const entry of this.entries.values()) apply(entry);
    for (const entry of this.temporaries) apply(entry);
  }

  setSlowMotion(on: boolean): void {
    this.slowMotion = on;
  }

  /** Outlines a slot's parts through everything in front of them (nothing when slot is undefined). */
  setHighlight(slot: string | undefined, rgb?: RGB): void {
    this.clearOverlays();
    this.highlightSlot = slot;
    this.highlightColor = rgb ?? HIGHLIGHT;
    const entry = slot ? this.entries.get(slot) : undefined;
    if (entry) {
      this.reveal = new Set([entry.slot]);
      this.overlayMaterial.color = toColor(this.highlightColor);
      this.overlayMaterial.opacity = this.highlightOpacity;
      for (const g of entry.groups) {
        g.overlay = new THREE.Mesh(g.mesh.geometry, this.overlayMaterial);
        g.overlay.matrixAutoUpdate = false;
        g.overlay.renderOrder = 10;
        this.root.add(g.overlay);
      }
      for (const m of entry.movers) {
        m.overlay = new THREE.Mesh(m.mesh.geometry, this.overlayMaterial);
        m.overlay.matrixAutoUpdate = false;
        m.overlay.renderOrder = 10;
        this.root.add(m.overlay);
      }
    } else {
      this.reveal = new Set();
    }
  }

  private clearOverlays(): void {
    for (const entry of this.entries.values()) {
      for (const g of entry.groups) {
        if (g.overlay) this.root.remove(g.overlay);
        g.overlay = undefined;
      }
      for (const m of entry.movers) {
        if (m.overlay) this.root.remove(m.overlay);
        m.overlay = undefined;
      }
    }
  }

  highlighted(): string | undefined {
    return this.highlightSlot;
  }

  /** Brief highlight pulse (e.g. a part finished installing). */
  flash(slot: string): void {
    if (!this.entries.has(slot)) return;
    const keepSlot = this.highlightSlot;
    const keepColor = this.highlightColor;
    this.setHighlight(slot, FLASH);
    this.highlightSlot = keepSlot;
    this.highlightColor = keepColor;
    this.flashTime = 0.7;
  }

  /** Builds a part as it would be installed now (plan with it projected). */
  private buildProjected(slot: string, partId: string): SlotBuild | undefined {
    const engine = this.engine;
    const layout = this.layout;
    if (!engine || !layout || !getPart(partId)) return undefined;
    const projected = { ...this.installed, [slot]: partId };
    const plan = Plan.compute(layout, projected);
    return MB.buildSlot(engine, layout, plan, projected, slot, partId);
  }

  /** Ghost preview of a part hovering just off its installed position: green when it can be installed, red when not. */
  showGhost(slot: string, partId: string, ok: boolean): void {
    this.clearGhost();
    const sb = this.buildProjected(slot, partId);
    if (!sb) return;
    const entry = this.makeEntry(slot, sb, true, ok ? GHOST_OK : GHOST_BAD);
    this.showEntry(entry);
    this.ghost = entry;
    this.ghostClock = 0;
    this.temporaries.push(entry);
    if (sb.internal) this.setAutoCut("ghost", true);
  }

  clearGhost(): void {
    const ghost = this.ghost;
    if (ghost) {
      this.ghost = undefined;
      this.removeTemporary(ghost);
      this.setAutoCut("ghost", false);
    }
  }

  /** Temporary part model driven by the install animation (the build only changes when the job completes). */
  addTemporary(slot: string, partId: string): Entry | undefined {
    const sb = this.buildProjected(slot, partId);
    if (!sb) return undefined;
    const entry = this.makeEntry(slot, sb, true);
    this.showEntry(entry);
    this.temporaries.push(entry);
    this.applyLooks(entry);
    if (this.isCut()) this.refreshCutaway();
    return entry;
  }

  removeTemporary(entry: Entry): void {
    const index = this.temporaries.indexOf(entry);
    if (index >= 0) this.temporaries.splice(index, 1);
    this.destroyEntry(entry);
  }

  entry(slot: string): Entry | undefined {
    return this.entries.get(slot);
  }

  setTransform(entry: Entry, cf: CF): void {
    entry.transform = cf;
  }

  setFastenerTransform(entry: Entry, index: number, cf: CF | undefined): void {
    if (cf) entry.fastenerTransforms.set(index, cf);
    else entry.fastenerTransforms.delete(index);
  }

  setVisible(entry: Entry, visible: boolean): void {
    entry.visible = visible;
  }

  /** World-space centre and radius of a slot's parts (or the whole engine). */
  focusOf(slot?: string): { center: V3; radius: number } | undefined {
    const list: Entry[] = [];
    if (slot) {
      const e = this.entries.get(slot);
      if (e) list.push(e);
    } else {
      list.push(...this.entries.values());
    }
    let lo: V3 | undefined;
    let hi: V3 | undefined;
    for (const entry of list) {
      for (const part of entry.build.parts) {
        const home = entry.build.home.get(part);
        if (!home) continue;
        const half = part.size.magnitude / 2;
        const p = home.position;
        const a = new V3(p.x - half, p.y - half, p.z - half);
        const b = new V3(p.x + half, p.y + half, p.z + half);
        lo = lo ? new V3(Math.min(lo.x, a.x), Math.min(lo.y, a.y), Math.min(lo.z, a.z)) : a;
        hi = hi ? new V3(Math.max(hi.x, b.x), Math.max(hi.y, b.y), Math.max(hi.z, b.z)) : b;
      }
    }
    if (!lo || !hi) return undefined;
    const center = lo.add(hi).div(2);
    return { center: this.mount.mul(this.rock).pointToWorld(center), radius: hi.sub(lo).magnitude / 2 };
  }

  /** Workbench top in engine space (where parts are picked up and set down). */
  benchCFrame(): CF {
    const bench = this.options.bench;
    return bench ? this.mount.inverse().mul(bench) : CF.at(0, 1, -6);
  }

  /** Dyno absorber on a cart in front of the engine, driven off the crank snout while a pull runs. */
  setDyno(active: boolean): void {
    this.dynoWanted = active;
    if (!active) {
      if (this.dyno) {
        this.removeTemporary(this.dyno);
        this.dyno = undefined;
      }
      return;
    }
    const plan = this.plan;
    if (this.dyno || !plan) return;
    const sb = P.newSlot("Dyno", "dyno");
    const z = plan.pulleyZ - 1.25;
    const steel = P.LOOKS.darkSteel;
    P.cyl(sb, new V3(0, 0, z - 0.35), V3.Z, 0.7, 1.2, P.LOOKS.blue, { name: "Absorber" });
    P.box(sb, new V3(1.4, 0.12, 1.4), CF.at(0, plan.floorY + 0.5, z - 0.35), steel, { name: "CartDeck" });
    P.box(sb, new V3(0.3, -0.6 - plan.floorY - 0.5, 0.3), CF.at(0, (plan.floorY + 0.5 - 0.6) / 2, z - 0.35), steel, { name: "Pedestal" });
    P.box(sb, new V3(0.06, 0.5, 0.06), CF.at(0.75, -0.25, z - 0.35), P.LOOKS.yellow, { name: "LoadCellArm" });
    const shaftStart = new V3(0, 0, plan.pulleyZ - 0.06);
    const shaftEnd = new V3(0, 0, z);
    const length = shaftStart.sub(shaftEnd).magnitude;
    const shaft = P.cyl(sb, shaftStart.add(shaftEnd).div(2), V3.Z, length, 0.14, P.LOOKS.steel, { name: "DriveShaft" });
    const stripe = P.box(sb, new V3(0.02, 0.15, length * 0.9), CF.at(0, 0.07, (shaftStart.z + shaftEnd.z) / 2), P.LOOKS.yellow, {
      name: "ShaftStripe",
      shadow: false,
    });
    for (const part of [shaft, stripe]) P.mover(sb, part, { kind: "spin", source: "crank", center: V3.zero, axis: V3.Z, ratio: 1 });
    const entry = this.makeEntry("Dyno", sb, true);
    this.showEntry(entry);
    this.temporaries.push(entry);
    this.dyno = entry;
  }

  // ----- telemetry and animation ---------------------------------------------------------

  setTelemetry(t: Telemetry): void {
    this.target = t;
  }

  private covered(slot: string): boolean {
    const layout = this.layout;
    if (!layout) return false;
    const map = layout.isRotary ? MB.ROTARY_COVERED_BY : MB.COVERED_BY;
    const covers = Object.prototype.hasOwnProperty.call(map, slot) ? map[slot] : undefined;
    if (!covers) return false;
    return covers.every((c) => this.installed[c] !== undefined);
  }

  /** Whether a slot's parts can be seen at all right now. */
  private exposed(entry: Entry): boolean {
    if (entry.temporary || !this.covered(entry.slot)) return true;
    return this.isCut() || this.explode > 0.001 || this.reveal.has(entry.slot);
  }

  private integrate(dt: number): void {
    const s = this.smooth;
    const t = this.target;
    s.rpm = approach(s.rpm, t.rpm, dt, 0.08);
    s.throttle = approach(s.throttle, t.throttle, dt, 0.05);
    s.torque = approach(s.torque, t.torque, dt, 0.12);
    s.egt = approach(s.egt, t.egt, dt, 0.6);
    s.fan = approach(s.fan, t.fan, dt, 0.8);
    s.wastegate = approach(s.wastegate, t.wastegate, dt, 0.06);
    s.bov = approach(s.bov, t.bov, dt, 0.04);
    s.running = t.running;
    s.cranking = t.cranking;
    const turbos = s.turbos ?? [];
    if (t.turbos) t.turbos.forEach((speed, i) => (turbos[i] = approach(turbos[i] ?? 0, speed, dt, 0.15)));
    s.turbos = turbos;

    const frame = Math.max(dt, 1 / 240);
    const crankCap = MAX_REVS_PER_FRAME / frame;
    const wheelCap = WHEEL_REVS_PER_FRAME / frame;
    const slow = this.slowMotion ? SLOW_MOTION : 1;
    const angles = this.state.angles;
    const crankRevs = visualRate((s.rpm / 60) * slow, crankCap);
    angles.crank = ((angles.crank ?? 0) + crankRevs * 2 * Math.PI * dt) % (12 * Math.PI);
    // Electric fan up to about 2400 RPM.
    const fanRevs = visualRate(s.fan * 40 * slow, wheelCap);
    angles.fan = ((angles.fan ?? 0) + fanRevs * 2 * Math.PI * dt) % (2 * Math.PI);
    // Turbo shafts (up to ~150 000 RPM) compressed into a visible spin that still shows spool-up.
    turbos.forEach((speed, i) => {
      const key = "turbo" + (i + 1);
      const revs = visualRate(clamp(speed, 0, 1.5) * 2500 * slow, wheelCap);
      angles[key] = ((angles[key] ?? 0) + revs * 2 * Math.PI * dt) % (2 * Math.PI);
    });
    const ch = this.state.channels;
    ch.throttle = clamp(s.throttle, 0, 1);
    ch.wastegate = clamp(s.wastegate, 0, 1);
    ch.bov = clamp(s.bov, 0, 1);
  }

  /** Torque reaction roll about the crank plus firing shake at low RPM. */
  private computeRock(): CF {
    const s = this.smooth;
    const engine = this.engine;
    const layout = this.layout;
    if (!engine || !layout || !(s.running || s.cranking)) return CF.identity;
    const roll = -clamp(s.torque / this.torqueRef, -1.5, 1.5) * 0.006;
    const pulses = layout.isRotary ? Geo.rotorList(layout).length : (engine.cylinders ?? 4) / 2;
    const character = layout.isDiesel ? 1.6 : layout.isRotary ? 0.4 : 1;
    let amplitude = 0.0022 * character * clamp(1 - s.rpm / 3200, 0.15, 1);
    if (s.cranking && !s.running) amplitude = 0.004 * character;
    const shake = Math.sin((this.state.angles.crank ?? 0) * pulses) * amplitude;
    return CF.angles(0, 0, roll + shake);
  }

  /** Advances the animation and poses every part. */
  step(dt: number): void {
    if (this.destroyed) return;
    this.integrate(dt);
    if (Math.abs(this.explode - this.explodeTarget) > 1e-4) {
      this.explode = approach(this.explode, this.explodeTarget, dt, 0.14);
      if (Math.abs(this.explode - this.explodeTarget) < 0.002) this.explode = this.explodeTarget;
    }
    this.rock = this.computeRock();

    // Ghost bobs just off its seat.
    const ghost = this.ghost;
    if (ghost) {
      this.ghostClock += dt;
      const scale = this.plan ? this.plan.scale : 1;
      const lift = (0.35 + 0.06 * Math.sin(this.ghostClock * 3)) * scale;
      ghost.transform = CF.at(ghost.build.approach.mul(lift));
    }

    // Highlight flash.
    if (this.flashTime > 0) {
      this.flashTime -= dt;
      if (this.flashTime <= 0) {
        this.setHighlight(this.highlightSlot, this.highlightColor);
        this.overlayMaterial.opacity = this.highlightOpacity;
      } else {
        this.overlayMaterial.opacity = 0.55 - 0.4 * (1 - this.flashTime / 0.7);
      }
    }

    // Glow at 5 Hz, only when it changes visibly.
    this.glowTimer -= dt;
    if (this.glowTimer <= 0) {
      this.glowTimer = 0.2;
      const amount = glowAmount(this.smooth.egt);
      if (Math.abs(amount - this.glowLevel) > 0.02) this.applyGlow(amount);
    }
    const collector = this.anchorWorld("Collector1");
    if (collector) this.light.position.set(collector.position.x, collector.position.y, collector.position.z);
    this.light.visible = collector !== undefined && this.light.intensity > 0.01;
    this.pose();
  }

  private slotOffset(entry: Entry): CF {
    const explode = entry.build.explode;
    if (this.explode > 0 && !entry.temporary && !explode.equals(V3.zero)) return CF.at(explode.mul(this.explode)).mul(entry.transform);
    return entry.transform;
  }

  private pose(): void {
    const base = this.mount.mul(this.rock);
    const layout = this.layout;
    const poseEntry = (entry: Entry): void => {
      const shown = entry.visible && this.exposed(entry);
      entry.root.visible = shown;
      if (!shown) return;
      const slotCf = base.mul(this.slotOffset(entry));
      for (const g of entry.groups) {
        const f = g.fastener >= 0 ? entry.fastenerTransforms.get(g.fastener) : undefined;
        const cf = f ? slotCf.mul(f) : slotCf;
        setMatrix(g.mesh, cf);
        if (g.overlay) setMatrix(g.overlay, cf);
      }
      for (const l of entry.labels) {
        const f = l.fastener >= 0 ? entry.fastenerTransforms.get(l.fastener) : undefined;
        setMatrix(l.mesh, (f ? slotCf.mul(f) : slotCf).mul(l.home), l.size);
      }
      if (layout) {
        for (const m of entry.movers) {
          const cf = slotCf.mul(Pose.of(layout, m.mover, entry.build.home.get(m.part) as CF, this.state));
          setMatrix(m.mesh, cf, m.part.size);
          if (m.overlay) setMatrix(m.overlay, cf, m.part.size);
        }
      }
    };
    for (const entry of this.entries.values()) poseEntry(entry);
    for (const entry of this.temporaries) poseEntry(entry);
    if (this.adapter) poseEntry(this.adapter);
  }

  setMount(mount: CF): void {
    this.mount = mount;
  }

  /** Slot whose part a ray (world space) hits first, if any. */
  pick(raycaster: THREE.Raycaster): string | undefined {
    const targets: THREE.Object3D[] = [];
    for (const entry of this.entries.values()) if (entry.root.visible) targets.push(entry.root);
    this.root.updateMatrixWorld(true);
    const hits = raycaster.intersectObjects(targets, true);
    for (const hit of hits) {
      if (!hit.object.visible) continue;
      let obj: THREE.Object3D | null = hit.object;
      while (obj && obj.parent !== this.root) obj = obj.parent;
      if (obj && this.entries.has(obj.name)) return obj.name;
    }
    return undefined;
  }

  dispose(): void {
    if (this.destroyed) return;
    this.destroyed = true;
    this.clearAll();
    for (const entry of [...this.temporaries]) this.removeTemporary(entry);
    this.scene.remove(this.root);
    this.scene.remove(this.light);
    this.overlayMaterial.dispose();
    this.rebuiltListeners.clear();
  }
}
