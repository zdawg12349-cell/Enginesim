// Visual effects driven by the engine state and the simulation's events:
//   * exhaust flames for overrun pops and anti-lag / two-step bangs,
//   * exhaust smoke from the mixture (black diesel smoke when over-fuelled,
//     grey when a petrol engine runs very rich, white vapour when cold),
//   * coolant steam when the engine overheats,
//   * sparks and oil smoke when a component fails.
// Flames and sparks are glowing primitives; smoke is soft sprites drawn from
// a procedurally generated texture.

import * as THREE from "three";
import type { SimEvent, Snapshot } from "../sim/engineSimulation";
import { clamp } from "../util/math";
import type { EngineView } from "./engineView";
import { color } from "./materials";
import { CF, V3 } from "./math3d";
import type { RGB } from "./parts";

export const MAX_TIPS = 4;
export const MAX_FLAMES = 24;
export const MAX_SPARKS = 48;
export const MAX_PUFFS = 220;
export const FLAME_TIME = 0.14;
export const POP_FLAME_TIME = 0.06;
export const SPARK_TIME = 0.7;
export const START_PUFF = 1.4;

const FLAME_CORE: RGB = [255, 196, 96];
const FLAME_OUTER: RGB = [255, 110, 40];
const FLAME_LEAN: RGB = [110, 150, 255];
const SPARK: RGB = [255, 210, 120];

export interface SmokeTelemetry {
  running?: boolean;
  cranking?: boolean;
  lambda?: number;
  loadFraction?: number;
  throttle?: number;
  rpm?: number;
  coolant?: number;
}

/** Smoke opacity (0..1) and colour from the mixture (pure). */
export function exhaustSmoke(t: SmokeTelemetry, diesel: boolean): [number, RGB] {
  if (!t.running && !t.cranking) return [0, [255, 255, 255]];
  const lambda = t.lambda ?? 1;
  const load = clamp(t.loadFraction ?? t.throttle ?? 0, 0, 1);
  const rpm = t.rpm ?? 0;
  const flow = clamp(0.25 + rpm / 5000, 0.25, 1.4);
  if (diesel) {
    // Diesels smoke when the fuel outruns the air (low boost, big step).
    const rich = clamp((1.35 - lambda) / 0.3, 0, 1);
    const opacity = rich * (0.25 + 0.75 * load) * 0.6 * flow;
    if (opacity > 0.02) return [Math.min(opacity, 0.75), [28, 28, 30]];
  } else {
    const rich = clamp((0.82 - lambda) / 0.15, 0, 1);
    const opacity = rich * 0.35 * flow;
    if (opacity > 0.02) return [opacity, [90, 92, 96]];
  }
  // Cold engine: condensation vapour.
  const coolant = t.coolant ?? 80;
  if (coolant < 45) return [clamp((45 - coolant) / 25, 0, 1) * 0.18, [235, 236, 240]];
  return [0, [255, 255, 255]];
}

/** Steam from the cooling system (0..1). */
export function steam(t: SmokeTelemetry): number {
  return clamp(((t.coolant ?? 0) - 112) / 14, 0, 1);
}

interface Flame {
  meshes: THREE.Mesh[];
  materials: THREE.MeshBasicMaterial[];
  age: number;
  life: number;
  size: number;
  cf: CF;
  inUse: boolean;
}

interface Spark {
  mesh: THREE.Mesh;
  velocity: V3;
  position: V3;
  age: number;
  inUse: boolean;
}

interface Puff {
  sprite: THREE.Sprite;
  material: THREE.SpriteMaterial;
  velocity: V3;
  position: V3;
  age: number;
  life: number;
  size: number;
  opacity: number;
  inUse: boolean;
}

function smokeTexture(): THREE.Texture | null {
  if (typeof document === "undefined") return null;
  const c = document.createElement("canvas");
  c.width = 64;
  c.height = 64;
  const ctx = c.getContext("2d");
  if (!ctx) return null;
  const g = ctx.createRadialGradient(32, 32, 2, 32, 32, 31);
  g.addColorStop(0, "rgba(255,255,255,1)");
  g.addColorStop(0.45, "rgba(255,255,255,0.55)");
  g.addColorStop(1, "rgba(255,255,255,0)");
  ctx.fillStyle = g;
  ctx.fillRect(0, 0, 64, 64);
  const tex = new THREE.CanvasTexture(c);
  tex.colorSpace = THREE.SRGBColorSpace;
  return tex;
}

const cylinder = new THREE.CylinderGeometry(0.5, 0.5, 1, 14, 1).rotateZ(-Math.PI / 2);
const sparkBox = new THREE.BoxGeometry(1, 1, 1);

export class Effects {
  readonly group = new THREE.Group();
  private flames: Flame[] = [];
  private sparks: Spark[] = [];
  private puffs: Puff[] = [];
  private flameLight = new THREE.PointLight(color(FLAME_OUTER), 0, 12, 2);
  private sparkMaterial = new THREE.MeshBasicMaterial({ color: color(SPARK), transparent: true, blending: THREE.AdditiveBlending, depthWrite: false });
  private texture = smokeTexture();
  private failureSmoke = 0;
  private puff = 0;
  private emitClock = 0;
  private steamClock = 0;
  reducedMotion = false;
  private random: () => number;

  constructor(scene: THREE.Scene, random: () => number = Math.random) {
    this.random = random;
    this.group.name = "Effects";
    scene.add(this.group);
    this.flameLight.visible = false;
    scene.add(this.flameLight);
  }

  // ----- flames -------------------------------------------------------------------

  private flame(): Flame | undefined {
    const free = this.flames.find((f) => !f.inUse);
    if (free) return free;
    if (this.flames.length >= MAX_FLAMES) return undefined;
    const materials = [FLAME_CORE, FLAME_OUTER, FLAME_LEAN].map(
      (c) => new THREE.MeshBasicMaterial({ color: color(c), transparent: true, opacity: 0, blending: THREE.AdditiveBlending, depthWrite: false }),
    );
    const meshes = materials.map((m) => {
      const mesh = new THREE.Mesh(cylinder, m);
      mesh.matrixAutoUpdate = false;
      mesh.visible = false;
      mesh.renderOrder = 5;
      this.group.add(mesh);
      return mesh;
    });
    const flame: Flame = { meshes, materials, age: 0, life: 0, size: 1, cf: CF.identity, inUse: false };
    this.flames.push(flame);
    return flame;
  }

  /** A flame out of an exhaust tip (cf: tip, LookVector out of the pipe). */
  spawnFlame(cf: CF, size: number, life: number): void {
    const flame = this.flame();
    if (!flame) return;
    flame.inUse = true;
    flame.age = 0;
    flame.life = life;
    flame.size = size;
    flame.cf = cf;
    for (const m of flame.meshes) m.visible = true;
  }

  private poseFlame(flame: Flame, t: number): number {
    // Fast bloom, then the flame shortens and fades from the base outward.
    const grow = Math.min(1, t / 0.25);
    const fade = clamp((t - 0.35) / 0.65, 0, 1);
    const length = flame.size * (0.5 + 1.1 * grow) * (1 - 0.4 * fade);
    const width = flame.size * 0.32 * (1 - 0.3 * fade);
    const shares = [0.55, 0.8, 1];
    const widths = [0.55, 0.85, 1.05];
    const base = [0.05, 0.3, 0.55];
    const turn = CF.angles(0, Math.PI / 2, 0); // cylinder axis is X
    flame.meshes.forEach((mesh, i) => {
      const l = length * shares[i];
      const w = width * widths[i];
      const cf = flame.cf.mul(CF.at(0, 0, -l / 2)).mul(turn);
      mesh.matrix.fromArray(cf.toArray(undefined, new V3(l, w, w)));
      mesh.matrixWorldNeedsUpdate = true;
      const b = base[i];
      flame.materials[i].opacity = 1 - (b + (1 - b) * fade);
    });
    return 4 * flame.size * (1 - fade);
  }

  // ----- sparks ---------------------------------------------------------------------

  spawnSparks(origin: V3, count: number): void {
    for (let n = 0; n < count; n++) {
      let spark = this.sparks.find((s) => !s.inUse);
      if (!spark && this.sparks.length < MAX_SPARKS) {
        const mesh = new THREE.Mesh(sparkBox, this.sparkMaterial);
        mesh.matrixAutoUpdate = false;
        this.group.add(mesh);
        spark = { mesh, velocity: V3.zero, position: V3.zero, age: 0, inUse: false };
        this.sparks.push(spark);
      }
      if (!spark) return;
      const theta = this.random() * Math.PI * 2;
      const up = 0.4 + this.random() * 0.8;
      spark.velocity = new V3(Math.cos(theta), up, Math.sin(theta)).mul(8 + this.random() * 10);
      spark.position = origin;
      spark.age = 0;
      spark.inUse = true;
      spark.mesh.visible = true;
    }
  }

  // ----- smoke --------------------------------------------------------------------------

  private emitPuff(at: V3, direction: V3, rgb: RGB, opacity: number, size: number, rise: number, life: number): void {
    let puff = this.puffs.find((p) => !p.inUse);
    if (!puff && this.puffs.length < MAX_PUFFS) {
      const material = new THREE.SpriteMaterial({ map: this.texture, transparent: true, depthWrite: false, opacity: 0 });
      const sprite = new THREE.Sprite(material);
      this.group.add(sprite);
      puff = { sprite, material, velocity: V3.zero, position: V3.zero, age: 0, life: 1, size: 1, opacity: 0, inUse: false };
      this.puffs.push(puff);
    }
    if (!puff) return;
    const r = this.random;
    puff.position = at;
    puff.velocity = direction.mul(2 + r() * 1.5).add(new V3((r() - 0.5) * 0.8, rise * (0.7 + r() * 0.6), (r() - 0.5) * 0.8));
    puff.age = 0;
    puff.life = life * (0.8 + r() * 0.4);
    puff.size = size;
    puff.opacity = opacity;
    puff.material.color = color(rgb);
    puff.inUse = true;
    puff.sprite.visible = true;
  }

  // ----- events -----------------------------------------------------------------------

  private tips(view: EngineView): CF[] {
    const list: CF[] = [];
    for (let i = 1; i <= MAX_TIPS; i++) {
      const cf = view.anchorWorld("ExhaustTip" + i);
      if (cf) list.push(cf);
    }
    return list;
  }

  onEvent(event: SimEvent, view: EngineView): void {
    const kind = event.t;
    if (kind === "Bang" || kind === "Pop") {
      const tips = this.tips(view);
      if (tips.length === 0) return;
      const intensity = clamp(typeof event.i === "number" ? event.i : 0.5, 0.1, 1.5);
      if (kind === "Bang" && event.flame) {
        for (const cf of tips) this.spawnFlame(cf, 0.9 + 0.8 * intensity, FLAME_TIME * (0.8 + intensity * 0.4));
      } else if (kind === "Pop" && intensity > 0.6) {
        // Only the hotter overrun pops show a lick of flame.
        const cf = tips[Math.floor(this.random() * tips.length)];
        this.spawnFlame(cf, 0.35 + 0.3 * intensity, POP_FLAME_TIME);
      }
    } else if (kind === "Failure") {
      this.failureSmoke = 8;
      const cf = view.anchorWorld("Thermostat") ?? view.mount;
      this.spawnSparks(cf.position, this.reducedMotion ? 8 : 22);
    } else if (kind === "Start") {
      // A diesel clears its throat on start-up.
      if (view.engine?.fuel === "Diesel") this.puff = START_PUFF;
    }
  }

  /** Clears lingering smoke when the engine on the stand changes. */
  reset(): void {
    this.failureSmoke = 0;
    this.puff = 0;
    for (const p of this.puffs) {
      p.inUse = false;
      p.sprite.visible = false;
    }
  }

  // ----- frame update -----------------------------------------------------------------------

  step(dt: number, view: EngineView, telemetry: Snapshot | undefined): void {
    // Flames.
    let light = 0;
    let lightAt: CF | undefined;
    for (const flame of this.flames) {
      if (!flame.inUse) continue;
      flame.age += dt;
      const t = flame.age / Math.max(flame.life, 0.01);
      if (t >= 1) {
        flame.inUse = false;
        for (const m of flame.meshes) m.visible = false;
      } else {
        const l = this.poseFlame(flame, t);
        if (l > light) {
          light = l;
          lightAt = flame.cf;
        }
      }
    }
    this.flameLight.visible = light > 0.01;
    this.flameLight.intensity = light * 6;
    if (lightAt) this.flameLight.position.set(lightAt.position.x, lightAt.position.y, lightAt.position.z);

    // Sparks.
    for (const spark of this.sparks) {
      if (!spark.inUse) continue;
      spark.age += dt;
      if (spark.age >= SPARK_TIME) {
        spark.inUse = false;
        spark.mesh.visible = false;
        continue;
      }
      spark.velocity = spark.velocity.add(new V3(0, -60 * dt, 0));
      spark.position = spark.position.add(spark.velocity.mul(dt));
      const cf = CF.lookAt(spark.position, spark.position.add(spark.velocity));
      spark.mesh.matrix.fromArray(cf.toArray(undefined, new V3(0.05, 0.05, 0.22)));
      spark.mesh.matrixWorldNeedsUpdate = true;
    }
    this.sparkMaterial.opacity = 1;

    // Exhaust smoke and steam emission.
    const t: SmokeTelemetry = telemetry ?? {};
    const diesel = view.engine?.fuel === "Diesel";
    let [opacity, rgb] = exhaustSmoke(t, diesel);
    if (this.puff > 0) {
      this.puff = Math.max(0, this.puff - dt);
      const puff = (0.55 * this.puff) / START_PUFF;
      if (puff > opacity) {
        opacity = puff;
        rgb = [60, 60, 64];
      }
    }
    if (this.failureSmoke > 0) {
      this.failureSmoke = Math.max(0, this.failureSmoke - dt);
      opacity = Math.max(opacity, 0.45 * Math.min(1, this.failureSmoke / 3));
      rgb = [120, 124, 140];
    }
    const size = 0.4 + 0.8 * clamp((t.rpm ?? 0) / 6000, 0, 1);
    if (opacity > 0.02) {
      this.emitClock += dt;
      const interval = this.reducedMotion ? 0.12 : 0.05;
      while (this.emitClock >= interval) {
        this.emitClock -= interval;
        for (const tip of this.tips(view)) this.emitPuff(tip.position, tip.lookVector, rgb, opacity, size, 2.5, 1.8);
      }
    } else {
      this.emitClock = 0;
    }
    const steamAmount = steam(t);
    const thermostat = view.anchorWorld("Thermostat");
    if (steamAmount > 0.02 && thermostat) {
      this.steamClock += dt;
      while (this.steamClock >= 0.08) {
        this.steamClock -= 0.08;
        this.emitPuff(thermostat.position, V3.Y.mul(0.3), [240, 242, 245], steamAmount * 0.5, 0.8, 4, 1.6);
      }
    } else {
      this.steamClock = 0;
    }

    // Puffs drift, grow and fade.
    for (const p of this.puffs) {
      if (!p.inUse) continue;
      p.age += dt;
      const k = p.age / p.life;
      if (k >= 1) {
        p.inUse = false;
        p.sprite.visible = false;
        continue;
      }
      p.velocity = p.velocity.mul(Math.exp(-1.6 * dt)).add(new V3(0, 0.8 * dt, 0));
      p.position = p.position.add(p.velocity.mul(dt));
      const s = p.size * (0.6 + 2.2 * k);
      p.sprite.position.set(p.position.x, p.position.y, p.position.z);
      p.sprite.scale.set(s, s, s);
      p.material.opacity = p.opacity * (1 - k) * Math.min(1, k * 6);
    }
  }

  dispose(): void {
    this.group.parent?.remove(this.group);
    this.flameLight.parent?.remove(this.flameLight);
    for (const f of this.flames) for (const m of f.materials) m.dispose();
    for (const p of this.puffs) p.material.dispose();
    this.sparkMaterial.dispose();
    this.texture?.dispose();
  }
}
