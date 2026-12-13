// The workshop bay the engine stands in: floor, back wall, engine stand,
// workbench, tool chest, shelving, tyres, ceiling light, name board and the
// hall around it. Original geometry made in code from primitives and
// procedural textures; no external assets. Bay frame: origin on the floor at
// the bay centre, the aisle toward -Z.

import * as THREE from "three";
import { WORKSHOP, workshopOption, type WorkshopOption } from "../data/progression";
import { color, materialFor, repeatedTexture, surfaceOf, type SurfaceLook } from "./materials";
import { CF, V3 } from "./math3d";
import type { RGB } from "./parts";
import { STAND_HEIGHT, STAND_POST_X } from "./workshopLayout";

const COLORS: Record<string, RGB> = {
  floor: [118, 120, 122],
  wall: [150, 92, 72],
  wallTrim: [46, 48, 52],
  steel: [96, 100, 106],
  darkSteel: [42, 44, 48],
  stand: [196, 56, 40],
  chest: [176, 28, 32],
  bench: [128, 96, 64],
  yellow: [232, 184, 36],
  light: [255, 244, 222],
  rubber: [26, 26, 28],
  cardboard: [176, 140, 96],
  ceiling: [58, 60, 66],
};

export const BAY_SIZE = new V3(44, 0, 38);
export const HALL_HEIGHT = 34;
/** Workbench in the bay frame; parts wait on its top (BENCH_TOP_HEIGHT up). */
export const BENCH_OFFSET = CF.at(-12, 0, 16);
export const BENCH_TOP_HEIGHT = 3.65;

/** Engine stand mount: the engine model's origin. Model +Z (rear) maps to the bay's +X, model +X (exhaust side) to -Z. */
export function standCFrame(): CF {
  return CF.at(0, STAND_HEIGHT, 4).mul(CF.angles(0, Math.PI / 2, 0));
}

export function benchTop(): CF {
  return BENCH_OFFSET.mul(CF.at(0, BENCH_TOP_HEIGHT, 0));
}

type Shape = "Block" | "Cylinder";

const box = new THREE.BoxGeometry(1, 1, 1);
const cylinder = new THREE.CylinderGeometry(0.5, 0.5, 1, 24, 1).rotateZ(-Math.PI / 2);

export interface BayLook {
  floor: WorkshopOption;
  walls: WorkshopOption;
  lighting: WorkshopOption;
}

export class Garage {
  readonly group = new THREE.Group();
  private floor!: THREE.Mesh;
  private backdrop!: THREE.Mesh;
  private fixture!: THREE.Mesh;
  readonly bayLight: THREE.SpotLight;
  private boardTexture?: THREE.CanvasTexture;
  private boardMaterial?: THREE.MeshStandardMaterial;
  private boardText = "";
  private ownMaterials: THREE.Material[] = [];

  constructor(scene: THREE.Scene) {
    this.group.name = "Garage";
    scene.add(this.group);
    this.bayLight = new THREE.SpotLight(0xfff4de, 1, 70, Math.PI / 3, 0.55, 1.2);
    this.build();
    scene.add(this.bayLight);
    scene.add(this.bayLight.target);
  }

  private part(size: V3, cf: CF, look: SurfaceLook, opts: { shape?: Shape; shadow?: boolean; name?: string } = {}): THREE.Mesh {
    const mesh = new THREE.Mesh(opts.shape === "Cylinder" ? cylinder : box, materialFor(look));
    mesh.name = opts.name ?? "";
    mesh.matrixAutoUpdate = false;
    mesh.matrix.fromArray(cf.toArray(undefined, size));
    mesh.castShadow = opts.shadow ?? true;
    mesh.receiveShadow = true;
    this.group.add(mesh);
    return mesh;
  }

  /** A large surface with a repeating texture (its own material). */
  private surface(size: V3, cf: CF, look: SurfaceLook, repeat: [number, number], name: string): THREE.Mesh {
    const material = new THREE.MeshStandardMaterial();
    this.ownMaterials.push(material);
    const mesh = new THREE.Mesh(box, material);
    mesh.name = name;
    mesh.matrixAutoUpdate = false;
    mesh.matrix.fromArray(cf.toArray(undefined, size));
    mesh.receiveShadow = true;
    mesh.userData.repeat = repeat;
    this.group.add(mesh);
    this.paintSurface(mesh, look);
    return mesh;
  }

  private paintSurface(mesh: THREE.Mesh, look: SurfaceLook): void {
    const material = mesh.material as THREE.MeshStandardMaterial;
    const surface = surfaceOf(look.material);
    const [rx, ry] = mesh.userData.repeat as [number, number];
    material.map?.dispose();
    material.map = repeatedTexture(look.material, rx, ry);
    material.color = color(look.color);
    material.metalness = surface.metalness;
    material.roughness = Math.max(0.06, surface.roughness * (1 - (look.reflectance ?? 0) * 2.5));
    material.envMapIntensity = 0.6 + (look.reflectance ?? 0) * 4;
    material.needsUpdate = true;
  }

  private build(): void {
    const L = (c: RGB, material = "SmoothPlastic", reflectance = 0): SurfaceLook => ({ color: c, material, reflectance });
    const size = BAY_SIZE;
    // Hall floor, walls and ceiling.
    this.surface(new V3(160, 0.2, 120), CF.at(0, -0.1, -10), L(COLORS.floor, "Concrete", 0.02), [16, 12], "HallFloor");
    const wallLook = L([132, 84, 68], "Brick");
    this.surface(new V3(160, HALL_HEIGHT, 1), CF.at(0, HALL_HEIGHT / 2, size.z / 2 + 1.2), wallLook, [12, 4], "HallWall");
    this.surface(new V3(160, HALL_HEIGHT, 1), CF.at(0, HALL_HEIGHT / 2, -60), wallLook, [12, 4], "HallWallFar");
    for (const x of [-70, 70]) this.surface(new V3(1, HALL_HEIGHT, 120), CF.at(x, HALL_HEIGHT / 2, -10), wallLook, [9, 4], "HallWallSide");
    this.part(new V3(160, 0.6, 120), CF.at(0, HALL_HEIGHT + 0.3, -10), L(COLORS.ceiling, "Metal"), { shadow: false });
    // Wall skirting and roof trusses.
    this.part(new V3(160, 1.2, 0.3), CF.at(0, 0.6, size.z / 2 + 0.6), L(COLORS.wallTrim, "Metal"));
    for (let i = -3; i <= 3; i++) {
      this.part(new V3(0.8, 1.2, 120), CF.at(i * 22, HALL_HEIGHT - 1, -10), L(COLORS.darkSteel, "Metal"), { shadow: false });
    }
    // Aisle markings and the opposite bay row's floor.
    for (const z of [-size.z / 2 - 1, -size.z / 2 - 23]) this.part(new V3(150, 0.05, 0.5), CF.at(0, 0.03, z), L(COLORS.yellow), { shadow: false });
    for (let i = -6; i <= 6; i++) this.part(new V3(3, 0.05, 0.4), CF.at(i * 10, 0.03, -size.z / 2 - 12), L([236, 236, 236]), { shadow: false });
    // Roller door across the aisle.
    this.part(new V3(26, 20, 0.6), CF.at(0, 10, -59.4), L([150, 154, 160], "CorrodedMetal"));
    for (let i = 0; i < 12; i++) this.part(new V3(26, 0.12, 0.2), CF.at(0, 1 + i * 1.6, -59), L([110, 114, 120], "Metal"), { shadow: false });

    // Bay floor, hazard edge and backdrop.
    this.floor = this.surface(new V3(size.x, 0.1, size.z), CF.at(0, 0.05, 0), L([70, 74, 80], "Concrete", 0.04), [4.4, 3.8], "BayFloor");
    this.part(new V3(size.x, 0.12, 0.6), CF.at(0, 0.06, -size.z / 2 + 0.3), L(COLORS.yellow), { shadow: false });
    this.backdrop = this.surface(new V3(size.x - 2, 22, 0.4), CF.at(0, 11, size.z / 2 + 0.3), L(COLORS.wall, "Brick"), [5, 3], "BayBackdrop");
    // Partition walls to the neighbouring bays.
    for (const x of [-size.x / 2, size.x / 2]) this.part(new V3(0.4, 9, size.z * 0.6), CF.at(x, 4.5, size.z * 0.2), L([86, 90, 98], "Metal"));

    this.engineStand();
    this.workbench(BENCH_OFFSET);
    this.toolChest(CF.at(12, 0, 15));
    this.shelving(CF.at(18, 0, 4).mul(CF.angles(0, -Math.PI / 2, 0)), 1);
    this.tireStack(CF.at(-18, 0, 4), 3);
    this.nameBoard(CF.at(0, 14, size.z / 2 - 0.4));
    // Ceiling light over the stand.
    const fixtureCf = CF.at(0, HALL_HEIGHT - 4, 4);
    this.fixture = this.part(new V3(8, 0.4, 1.4), fixtureCf, L(COLORS.light, "Neon"), { shadow: false, name: "LightFixture" });
    this.part(new V3(8.4, 0.5, 1.8), fixtureCf.mul(CF.at(0, 0.4, 0)), L(COLORS.darkSteel, "Metal"), { shadow: false });
    this.bayLight.position.set(0, HALL_HEIGHT - 4.4, 4);
    this.bayLight.target.position.set(0, STAND_HEIGHT * 0.6, 4);
    this.bayLight.castShadow = true;
    this.bayLight.shadow.mapSize.set(2048, 2048);
    this.bayLight.shadow.bias = -0.0004;
    this.bayLight.shadow.normalBias = 0.02;
    this.bayLight.shadow.camera.near = 4;
    this.bayLight.shadow.camera.far = 45;
  }

  private engineStand(): void {
    const base = CF.at(0, 0, 4);
    const stand: SurfaceLook = { color: COLORS.stand, material: "Metal" };
    const rubber: SurfaceLook = { color: COLORS.rubber, material: "Rubber" };
    for (const x of [-3, 3]) {
      this.part(new V3(0.6, 0.5, 6), base.mul(CF.at(x, 0.6, 0)), stand);
      for (const z of [-2.6, 2.6]) {
        this.part(new V3(0.7, 0.7, 0.7), base.mul(CF.at(x, 0.35, z)), rubber, { shape: "Cylinder" });
      }
    }
    this.part(new V3(6.6, 0.5, 0.6), base.mul(CF.at(0, 0.6, 0)), stand);
    this.part(new V3(0.7, STAND_HEIGHT - 0.6, 0.7), base.mul(CF.at(STAND_POST_X, (STAND_HEIGHT + 0.6) / 2, 0)), stand);
    this.part(new V3(1.2, 1.4, 1.4), base.mul(CF.at(STAND_POST_X, STAND_HEIGHT, 0)), { color: COLORS.darkSteel, material: "Metal" });
  }

  private workbench(cf: CF): void {
    this.part(new V3(12, 0.5, 3.6), cf.mul(CF.at(0, 3.4, 0)), { color: COLORS.bench, material: "Wood" });
    for (const x of [-5.6, 5.6]) {
      for (const z of [-1.5, 1.5]) this.part(new V3(0.4, 3.2, 0.4), cf.mul(CF.at(x, 1.6, z)), { color: COLORS.darkSteel, material: "Metal" });
    }
    this.part(new V3(12, 6, 0.3), cf.mul(CF.at(0, 7, 1.9)), { color: [64, 66, 70], material: "Metal" });
    for (let i = 0; i <= 5; i++) {
      this.part(
        new V3(0.25, 1.6 + (i % 3) * 0.4, 0.2),
        cf.mul(CF.at(-4.5 + i * 1.8, 7, 1.7)).mul(CF.angles(0, 0, ((i % 2 === 0 ? 1 : -1) * 10 * Math.PI) / 180)),
        { color: i % 2 === 0 ? [190, 190, 196] : COLORS.chest, material: "Metal" },
        { shadow: false },
      );
    }
    this.part(new V3(1.2, 0.9, 1.4), cf.mul(CF.at(4.4, 4.1, -0.6)), { color: [40, 70, 120], material: "Metal" });
  }

  private toolChest(cf: CF): void {
    this.part(new V3(5, 5.2, 2.6), cf.mul(CF.at(0, 2.9, 0)), { color: COLORS.chest, material: "SmoothPlastic", reflectance: 0.05 });
    for (let i = 0; i <= 5; i++) {
      this.part(new V3(4.6, 0.08, 0.05), cf.mul(CF.at(0, 0.9 + i * 0.8, -1.32)), { color: COLORS.darkSteel, material: "Metal" }, { shadow: false });
      this.part(new V3(2.4, 0.12, 0.12), cf.mul(CF.at(0, 1.15 + i * 0.8, -1.38)), { color: [200, 200, 204], material: "Metal" }, { shadow: false });
    }
    for (const x of [-2, 2]) this.part(new V3(0.6, 0.6, 0.6), cf.mul(CF.at(x, 0.3, 0)), { color: COLORS.rubber, material: "Rubber" }, { shape: "Cylinder" });
  }

  private shelving(cf: CF, seed: number): void {
    for (const x of [-4.6, 4.6]) this.part(new V3(0.3, 10, 0.3), cf.mul(CF.at(x, 5, 0)), { color: [40, 90, 150], material: "Metal" });
    for (let level = 0; level <= 3; level++) {
      const y = 0.6 + level * 3;
      this.part(new V3(9.6, 0.25, 2.6), cf.mul(CF.at(0, y, 0)), { color: COLORS.steel, material: "Metal" });
      for (let j = 0; j <= 2; j++) {
        const w = 1.6 + ((seed + level + j) % 3) * 0.5;
        const red = (seed + j + level) % 4 === 0;
        this.part(new V3(w, 1.4, 1.8), cf.mul(CF.at(-3 + j * 3, y + 0.82, 0)), {
          color: red ? COLORS.chest : COLORS.cardboard,
          material: red ? "SmoothPlastic" : "Cardboard",
        });
      }
    }
  }

  private tireStack(cf: CF, count: number): void {
    for (let i = 0; i < count; i++) {
      this.part(new V3(1.4, 4.4, 4.4), cf.mul(CF.at(0, 0.7 + i * 1.4, 0)).mul(CF.angles(0, 0, Math.PI / 2)), { color: COLORS.rubber, material: "Rubber" }, { shape: "Cylinder" });
    }
  }

  private nameBoard(cf: CF): void {
    this.part(new V3(14, 3.2, 0.4), cf, { color: COLORS.darkSteel, material: "Metal" });
    if (typeof document === "undefined") return;
    const c = document.createElement("canvas");
    c.width = 1024;
    c.height = 234;
    this.boardTexture = new THREE.CanvasTexture(c);
    this.boardTexture.colorSpace = THREE.SRGBColorSpace;
    this.boardMaterial = new THREE.MeshStandardMaterial({ map: this.boardTexture, roughness: 0.7, emissive: 0xffffff, emissiveIntensity: 0.25, emissiveMap: this.boardTexture });
    this.ownMaterials.push(this.boardMaterial);
    const plane = new THREE.Mesh(new THREE.PlaneGeometry(13.6, 3.0), this.boardMaterial);
    // Faces the aisle (-Z).
    plane.matrixAutoUpdate = false;
    plane.matrix.fromArray(cf.mul(CF.at(0, 0, -0.21)).mul(CF.angles(0, Math.PI, 0)).toArray());
    this.group.add(plane);
    this.setBoard("BAY 1  ·  OPEN");
  }

  /** Text on the bay's name board (e.g. the build on the stand). */
  setBoard(text: string): void {
    if (!this.boardTexture || text === this.boardText) return;
    this.boardText = text;
    const c = this.boardTexture.image as HTMLCanvasElement;
    const ctx = c.getContext("2d");
    if (!ctx) return;
    ctx.fillStyle = "#2a2c30";
    ctx.fillRect(0, 0, c.width, c.height);
    let size = 120;
    ctx.font = `700 ${size}px system-ui, sans-serif`;
    const w = ctx.measureText(text).width;
    if (w > c.width * 0.92) {
      size *= (c.width * 0.92) / w;
      ctx.font = `700 ${size}px system-ui, sans-serif`;
    }
    ctx.fillStyle = "#f0f0f0";
    ctx.textAlign = "center";
    ctx.textBaseline = "middle";
    ctx.fillText(text, c.width / 2, c.height / 2);
    this.boardTexture.needsUpdate = true;
  }

  /** Applies the owner's look: floor finish, back wall and the bay light. Unknown ids fall back to the free defaults. */
  applyLook(look: { floor?: string; walls?: string; lighting?: string } | undefined): BayLook {
    const applied: BayLook = {
      floor: workshopOption("floor", look?.floor) ?? WORKSHOP.floor[0],
      walls: workshopOption("walls", look?.walls) ?? WORKSHOP.walls[0],
      lighting: workshopOption("lighting", look?.lighting) ?? WORKSHOP.lighting[0],
    };
    const rgb = (o: WorkshopOption): RGB => [o.rgb[0], o.rgb[1], o.rgb[2]];
    this.paintSurface(this.floor, { color: rgb(applied.floor), material: applied.floor.material, reflectance: applied.floor.reflectance ?? 0 });
    this.paintSurface(this.backdrop, { color: rgb(applied.walls), material: applied.walls.material });
    this.fixture.material = materialFor({ color: rgb(applied.lighting), material: "Neon" });
    this.bayLight.color = color(rgb(applied.lighting));
    // Brightness 2.4 (the default) maps to a well lit bay.
    this.bayLight.intensity = (applied.lighting.brightness ?? 2.4) * 85;
    return applied;
  }

  setShadows(on: boolean): void {
    this.bayLight.castShadow = on;
  }

  dispose(): void {
    this.group.parent?.remove(this.group);
    this.bayLight.parent?.remove(this.bayLight);
    for (const m of this.ownMaterials) {
      (m as THREE.MeshStandardMaterial).map?.dispose();
      m.dispose();
    }
    this.boardTexture?.dispose();
  }
}
