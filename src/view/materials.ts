// Surface looks for three.js. Every material is a MeshStandardMaterial tuned
// per surface kind; the few textures (concrete, brick, planks, tiles, diamond
// plate, rust) are drawn procedurally on canvases at start-up, so the game
// ships no image files.

import * as THREE from "three";
import type { RGB } from "./parts";

/** A part look or any garage surface (material is a surface kind name). */
export interface SurfaceLook {
  color: RGB;
  material: string;
  reflectance?: number;
  transparency?: number;
}

export type SurfaceKind =
  | "Metal"
  | "Foil"
  | "Slate"
  | "Rubber"
  | "Plastic"
  | "SmoothPlastic"
  | "Fabric"
  | "DiamondPlate"
  | "Neon"
  | "Concrete"
  | "Brick"
  | "Wood"
  | "WoodPlanks"
  | "CeramicTiles"
  | "CorrodedMetal"
  | "Cardboard"
  | "Glass";

interface Surface {
  metalness: number;
  roughness: number;
  texture?: TextureKind;
}

type TextureKind = "concrete" | "brick" | "planks" | "tiles" | "diamond" | "rust" | "wood" | "fabric";

const SURFACES: Record<SurfaceKind, Surface> = {
  Metal: { metalness: 0.7, roughness: 0.45 },
  Foil: { metalness: 0.85, roughness: 0.3 },
  Slate: { metalness: 0.1, roughness: 0.9 },
  Rubber: { metalness: 0, roughness: 0.95 },
  Plastic: { metalness: 0, roughness: 0.6 },
  SmoothPlastic: { metalness: 0, roughness: 0.35 },
  Fabric: { metalness: 0, roughness: 1, texture: "fabric" },
  DiamondPlate: { metalness: 0.6, roughness: 0.5, texture: "diamond" },
  Neon: { metalness: 0, roughness: 0.5 },
  Concrete: { metalness: 0, roughness: 0.92, texture: "concrete" },
  Brick: { metalness: 0, roughness: 0.9, texture: "brick" },
  Wood: { metalness: 0, roughness: 0.75, texture: "wood" },
  WoodPlanks: { metalness: 0, roughness: 0.75, texture: "planks" },
  CeramicTiles: { metalness: 0, roughness: 0.25, texture: "tiles" },
  CorrodedMetal: { metalness: 0.5, roughness: 0.8, texture: "rust" },
  Cardboard: { metalness: 0, roughness: 0.95 },
  Glass: { metalness: 0, roughness: 0.05 },
};

export function surfaceOf(name: string): Surface {
  return Object.prototype.hasOwnProperty.call(SURFACES, name) ? SURFACES[name as SurfaceKind] : SURFACES.SmoothPlastic;
}

/** sRGB 0..255 to a three.js colour (linear working space). */
export function color(rgb: RGB): THREE.Color {
  return new THREE.Color().setRGB(rgb[0] / 255, rgb[1] / 255, rgb[2] / 255, THREE.SRGBColorSpace);
}

export function lerpRGB(a: RGB, b: RGB, t: number): RGB {
  return [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t];
}

// ---------------------------------------------------------------------------
// Procedural textures (greyscale detail multiplied over the surface colour)
// ---------------------------------------------------------------------------

/** Deterministic pseudo-random numbers so the textures are the same every visit. */
function rng(seed: number): () => number {
  let s = seed >>> 0;
  return () => {
    s = (s + 0x6d2b79f5) >>> 0;
    let t = s;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function canvas(size: number): [HTMLCanvasElement, CanvasRenderingContext2D] | undefined {
  if (typeof document === "undefined") return undefined;
  const c = document.createElement("canvas");
  c.width = size;
  c.height = size;
  const ctx = c.getContext("2d");
  return ctx ? [c, ctx] : undefined;
}

function speckle(ctx: CanvasRenderingContext2D, size: number, count: number, base: number, spread: number, seed: number): void {
  const r = rng(seed);
  for (let i = 0; i < count; i++) {
    const v = Math.round(base + (r() - 0.5) * spread);
    ctx.fillStyle = `rgb(${v},${v},${v})`;
    const s = 1 + r() * 2;
    ctx.fillRect(r() * size, r() * size, s, s);
  }
}

function drawTexture(kind: TextureKind): HTMLCanvasElement | undefined {
  const size = 256;
  const made = canvas(size);
  if (!made) return undefined;
  const [c, ctx] = made;
  const r = rng(kind.length * 7919 + kind.charCodeAt(0));
  switch (kind) {
    case "concrete": {
      ctx.fillStyle = "rgb(228,228,228)";
      ctx.fillRect(0, 0, size, size);
      speckle(ctx, size, 5000, 225, 60, 11);
      // Expansion joints.
      ctx.fillStyle = "rgb(150,150,150)";
      ctx.fillRect(0, 0, size, 2);
      ctx.fillRect(0, 0, 2, size);
      break;
    }
    case "brick": {
      ctx.fillStyle = "rgb(200,200,200)"; // mortar
      ctx.fillRect(0, 0, size, size);
      const rows = 8;
      const h = size / rows;
      for (let row = 0; row < rows; row++) {
        const offset = row % 2 === 0 ? 0 : size / 8;
        for (let col = -1; col < 4; col++) {
          const v = Math.round(225 + (r() - 0.5) * 50);
          ctx.fillStyle = `rgb(${v},${v},${v})`;
          ctx.fillRect(col * (size / 4) + offset + 3, row * h + 3, size / 4 - 6, h - 6);
        }
      }
      break;
    }
    case "planks": {
      for (let i = 0; i < 6; i++) {
        const v = Math.round(215 + (r() - 0.5) * 40);
        ctx.fillStyle = `rgb(${v},${v},${v})`;
        ctx.fillRect(0, (i * size) / 6, size, size / 6);
        ctx.fillStyle = "rgb(120,120,120)";
        ctx.fillRect(0, (i * size) / 6, size, 2);
        ctx.fillRect(((i * 97) % 5) * 51, (i * size) / 6, 2, size / 6);
      }
      for (let i = 0; i < 120; i++) {
        ctx.strokeStyle = `rgba(90,90,90,${0.08 + r() * 0.1})`;
        const y = r() * size;
        ctx.beginPath();
        ctx.moveTo(0, y);
        ctx.bezierCurveTo(size / 3, y + (r() - 0.5) * 6, (2 * size) / 3, y + (r() - 0.5) * 6, size, y);
        ctx.stroke();
      }
      break;
    }
    case "wood": {
      ctx.fillStyle = "rgb(225,225,225)";
      ctx.fillRect(0, 0, size, size);
      for (let i = 0; i < 160; i++) {
        ctx.strokeStyle = `rgba(80,80,80,${0.06 + r() * 0.12})`;
        const y = r() * size;
        ctx.beginPath();
        ctx.moveTo(0, y);
        ctx.bezierCurveTo(size / 3, y + (r() - 0.5) * 10, (2 * size) / 3, y + (r() - 0.5) * 10, size, y);
        ctx.stroke();
      }
      break;
    }
    case "tiles": {
      ctx.fillStyle = "rgb(175,175,175)"; // grout
      ctx.fillRect(0, 0, size, size);
      for (let y = 0; y < 4; y++) {
        for (let x = 0; x < 4; x++) {
          const v = Math.round(245 + (r() - 0.5) * 12);
          ctx.fillStyle = `rgb(${v},${v},${v})`;
          ctx.fillRect(x * 64 + 2, y * 64 + 2, 60, 60);
        }
      }
      break;
    }
    case "diamond": {
      ctx.fillStyle = "rgb(200,200,200)";
      ctx.fillRect(0, 0, size, size);
      ctx.fillStyle = "rgb(250,250,250)";
      for (let y = 0; y < 8; y++) {
        for (let x = 0; x < 8; x++) {
          const cx = x * 32 + (y % 2) * 16 + 8;
          const cy = y * 32 + 16;
          ctx.save();
          ctx.translate(cx, cy);
          ctx.rotate(((y + x) % 2 === 0 ? 1 : -1) * 0.7);
          ctx.fillRect(-11, -3, 22, 6);
          ctx.restore();
        }
      }
      break;
    }
    case "rust": {
      ctx.fillStyle = "rgb(215,215,215)";
      ctx.fillRect(0, 0, size, size);
      for (let i = 0; i < 260; i++) {
        const v = Math.round(150 + r() * 90);
        ctx.fillStyle = `rgba(${v},${v},${v},0.5)`;
        ctx.beginPath();
        ctx.arc(r() * size, r() * size, 2 + r() * 12, 0, Math.PI * 2);
        ctx.fill();
      }
      break;
    }
    case "fabric": {
      ctx.fillStyle = "rgb(230,230,230)";
      ctx.fillRect(0, 0, size, size);
      ctx.fillStyle = "rgb(205,205,205)";
      for (let i = 0; i < size; i += 4) {
        ctx.fillRect(i, 0, 1, size);
        ctx.fillRect(0, i, size, 1);
      }
      break;
    }
  }
  return c;
}

const textures = new Map<TextureKind, THREE.Texture | null>();

function textureFor(kind: TextureKind): THREE.Texture | null {
  if (textures.has(kind)) return textures.get(kind) ?? null;
  const c = drawTexture(kind);
  let tex: THREE.Texture | null = null;
  if (c) {
    tex = new THREE.CanvasTexture(c);
    tex.wrapS = THREE.RepeatWrapping;
    tex.wrapT = THREE.RepeatWrapping;
    tex.colorSpace = THREE.SRGBColorSpace;
    tex.anisotropy = 4;
  }
  textures.set(kind, tex);
  return tex;
}

/** A texture of the given kind repeated `rx` x `ry` times (a clone, so repeats can differ). */
export function repeatedTexture(material: string, rx: number, ry: number): THREE.Texture | null {
  const kind = surfaceOf(material).texture;
  if (!kind) return null;
  const base = textureFor(kind);
  if (!base) return null;
  const tex = base.clone();
  tex.repeat.set(rx, ry);
  tex.needsUpdate = true;
  return tex;
}

// ---------------------------------------------------------------------------
// Material cache
// ---------------------------------------------------------------------------

export interface LookOptions {
  /** Emissive glow 0..1 (Neon parts are always fully emissive). */
  emissive?: number;
  emissiveColor?: RGB;
  /** Use the surface's detail texture (off for small engine parts). */
  textured?: boolean;
  transparency?: number;
}

const cache = new Map<string, THREE.MeshStandardMaterial>();

function key(look: SurfaceLook, opts: LookOptions): string {
  const c = look.color;
  const e = opts.emissiveColor;
  return [
    Math.round(c[0]),
    Math.round(c[1]),
    Math.round(c[2]),
    look.material,
    (look.reflectance ?? 0).toFixed(3),
    (opts.transparency ?? look.transparency ?? 0).toFixed(3),
    (opts.emissive ?? 0).toFixed(2),
    e ? e.map((x) => Math.round(x)).join(",") : "",
    opts.textured ? "t" : "",
  ].join("|");
}

/** Shared material for a look. Never dispose the result; the cache owns it. */
export function materialFor(look: SurfaceLook, opts: LookOptions = {}): THREE.MeshStandardMaterial {
  const k = key(look, opts);
  const hit = cache.get(k);
  if (hit) return hit;
  const surface = surfaceOf(look.material);
  const reflectance = look.reflectance ?? 0;
  const transparency = opts.transparency ?? look.transparency ?? 0;
  const neon = look.material === "Neon";
  const m = new THREE.MeshStandardMaterial({
    color: color(look.color),
    metalness: surface.metalness,
    roughness: Math.max(0.06, surface.roughness * (1 - reflectance * 1.8)),
    envMapIntensity: 0.8 + reflectance * 3,
  });
  if (look.material === "Glass") {
    m.transparent = true;
    m.opacity = 0.35;
  }
  if (transparency > 0) {
    m.transparent = true;
    m.opacity = Math.max(0, 1 - transparency);
    m.depthWrite = transparency < 0.5;
  }
  const glow = neon ? 1 : (opts.emissive ?? 0);
  if (glow > 0) {
    m.emissive = color(opts.emissiveColor ?? look.color);
    m.emissiveIntensity = neon ? 1.6 : glow * 1.8;
  }
  if (opts.textured && surface.texture) {
    const tex = textureFor(surface.texture);
    if (tex) m.map = tex;
  }
  cache.set(k, m);
  return m;
}

/** Number of cached materials (for diagnostics). */
export function cachedMaterials(): number {
  return cache.size;
}
