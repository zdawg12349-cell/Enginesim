// Primitive builders for the procedural engine models. Every engine is built
// from basic shapes (boxes, cylinders, balls, wedges), so it needs no mesh or
// texture files. Builders produce plain data (PartSpec); the renderer turns it
// into three.js meshes, and the tests can check it without a GPU.
//
// A SlotBuild collects everything one part slot contributes:
//   parts      the shapes
//   home       engine-local reference frame of each part: where a static
//              part sits; for a mover, the frame Pose.of transforms
//   movers     animation bindings
//   fasteners  bolts the install animation threads in, in torque order
//   anchors    named engine-local frames (exhaust tip, intake mouth, ...)
//   approach   direction the part arrives from when it is installed
//   explode    offset used by the exploded view

import { CF, V3 } from "./math3d";

export type Material =
  | "Metal"
  | "Foil"
  | "Slate"
  | "Rubber"
  | "Plastic"
  | "SmoothPlastic"
  | "Fabric"
  | "DiamondPlate"
  | "Neon";

export type RGB = readonly [number, number, number];

export interface Look {
  color: RGB;
  material: Material;
  reflectance?: number;
  transparency?: number;
}

export type Shape = "Block" | "Cylinder" | "Ball" | "Wedge";

export interface Label {
  face: "Right" | "Top";
  text: string;
  color: RGB;
}

export interface PartSpec {
  name: string;
  slot: string;
  shape: Shape;
  /** Block/Wedge: box size. Cylinder: (length along local X, diameter, diameter). Ball: diameter. */
  size: V3;
  /** Current engine-local frame (rest pose after building). */
  cf: CF;
  look: Look;
  transparency: number;
  castShadow: boolean;
  cut: boolean;
  paintZone?: string;
  glow: boolean;
  cover: boolean;
  label?: Label;
}

export interface Fastener {
  parts: PartSpec[];
  seat: V3;
  axis: V3;
  length: number;
}

export type Mover =
  | { kind: "spin"; part: PartSpec; source: string; center: V3; axis: V3; ratio: number; phase?: number; cyl?: number; exhaust?: boolean; pointAt?: V3 }
  | { kind: "piston"; part: PartSpec; cyl: number; offset: CF }
  | { kind: "rod"; part: PartSpec; cyl: number; offset: CF }
  | { kind: "valve"; part: PartSpec; cyl: number; exhaust: boolean; dir: V3; lift: number }
  | { kind: "rotor"; part: PartSpec; rotor: number; offset: CF }
  | { kind: "channel"; part: PartSpec; channel: string; slide?: V3; center?: V3; axis?: V3; angle?: number };

/** A mover description before it is bound to a part. */
export type MoverSpec = Mover extends infer M ? (M extends Mover ? Omit<M, "part"> : never) : never;

export interface SlotBuild {
  slot: string;
  partId: string;
  parts: PartSpec[];
  home: Map<PartSpec, CF>;
  movers: Mover[];
  fasteners: Fastener[];
  anchors: Record<string, CF>;
  approach: V3;
  explode: V3;
  internal: boolean;
}

export interface PartOptions {
  name?: string;
  cut?: boolean;
  paint?: string;
  glow?: boolean;
  shadow?: boolean;
  transparency?: number;
}

const rgb = (r: number, g: number, b: number): RGB => [r, g, b];

export const LOOKS = {
  castIron: { color: rgb(74, 76, 80), material: "Metal" },
  aluminum: { color: rgb(172, 174, 178), material: "Metal" },
  castAluminum: { color: rgb(150, 152, 156), material: "Metal" },
  machined: { color: rgb(194, 196, 200), material: "Metal" },
  billet: { color: rgb(216, 218, 222), material: "Metal", reflectance: 0.15 },
  forged: { color: rgb(112, 114, 118), material: "Metal" },
  steel: { color: rgb(150, 152, 158), material: "Metal" },
  darkSteel: { color: rgb(52, 54, 58), material: "Metal" },
  chrome: { color: rgb(222, 224, 228), material: "Metal", reflectance: 0.32 },
  polished: { color: rgb(206, 208, 212), material: "Metal", reflectance: 0.25 },
  titanium: { color: rgb(142, 132, 168), material: "Foil" },
  burntTitanium: { color: rgb(96, 84, 160), material: "Foil", reflectance: 0.1 },
  copper: { color: rgb(184, 110, 64), material: "Metal" },
  bronze: { color: rgb(170, 122, 70), material: "Metal" },
  gold: { color: rgb(206, 168, 70), material: "Foil" },
  graphite: { color: rgb(44, 44, 48), material: "Slate" },
  rubber: { color: rgb(26, 26, 28), material: "Rubber" },
  plastic: { color: rgb(30, 30, 33), material: "Plastic" },
  greyPlastic: { color: rgb(70, 72, 76), material: "Plastic" },
  filterRed: { color: rgb(170, 34, 38), material: "Fabric" },
  filterBlack: { color: rgb(36, 36, 38), material: "Fabric" },
  heatShield: { color: rgb(186, 186, 180), material: "DiamondPlate" },
  coated: { color: rgb(60, 62, 66), material: "Plastic" },
  bore: { color: rgb(12, 12, 14), material: "SmoothPlastic", transparency: 0.35 },
  coolant: { color: rgb(40, 120, 70), material: "SmoothPlastic" },
  braided: { color: rgb(168, 170, 176), material: "Fabric" },
  red: { color: rgb(186, 32, 36), material: "SmoothPlastic" },
  blue: { color: rgb(32, 82, 180), material: "SmoothPlastic" },
  yellow: { color: rgb(222, 180, 30), material: "SmoothPlastic" },
  carbon: { color: rgb(28, 29, 32), material: "Fabric" },
  radiatorCore: { color: rgb(60, 62, 66), material: "DiamondPlate" },
} as const satisfies Record<string, Look>;

const FINISH: Record<string, keyof typeof LOOKS> = {
  Machined: "machined",
  Billet: "billet",
  Forged: "forged",
  Alloy: "aluminum",
  Titanium: "titanium",
  Steel: "steel",
  Polished: "polished",
  Coated: "coated",
  CNC: "billet",
};

/** Catalogue `visual.finish` keyword to a look. */
export function finishLook(finish: unknown, fallback: Look): Look {
  const key = typeof finish === "string" && Object.prototype.hasOwnProperty.call(FINISH, finish) ? FINISH[finish] : undefined;
  return key ? LOOKS[key] : fallback;
}

/** Paint finish to material and reflectance. */
export const PAINT_FINISH: Record<string, { material: Material; reflectance: number }> = {
  Gloss: { material: "SmoothPlastic", reflectance: 0.12 },
  Satin: { material: "SmoothPlastic", reflectance: 0.03 },
  Matte: { material: "Plastic", reflectance: 0 },
  Metallic: { material: "Foil", reflectance: 0.06 },
  Crinkle: { material: "Slate", reflectance: 0 },
};

// ---------------------------------------------------------------------------
// Frame helpers
// ---------------------------------------------------------------------------

/** Frame at `p` whose X axis points along `dir` (cylinders extend along X). */
export function axisCFrame(p: V3, dir: V3): CF {
  const x = dir.magnitude > 1e-6 ? dir.unit : V3.X;
  const ref = Math.abs(x.y) < 0.95 ? V3.Y : V3.Z;
  const z = x.cross(ref).unit;
  const y = z.cross(x).unit;
  return CF.fromMatrix(p, x, y, z);
}

/** Frame for a box whose Y axis follows `up` and Z axis follows `forward`. */
export function frame(p: V3, up: V3, forward: V3): CF {
  const y = up.unit;
  const zRaw = forward.sub(y.mul(forward.dot(y)));
  const z = zRaw.magnitude > 1e-6 ? zRaw.unit : y.cross(V3.X).unit;
  const x = y.cross(z);
  return CF.fromMatrix(p, x, y, z);
}

// ---------------------------------------------------------------------------
// Slot builds
// ---------------------------------------------------------------------------

export function newSlot(slot: string, partId: string): SlotBuild {
  return {
    slot,
    partId,
    parts: [],
    home: new Map(),
    movers: [],
    fasteners: [],
    anchors: {},
    approach: V3.Y,
    explode: V3.zero,
    internal: false,
  };
}

/** Smallest dimension a part is given; asking for less is counted as a builder bug. */
const MIN = 0.002;
export const diagnostics = { undersized: 0 };

function clampSize(v: V3): V3 {
  if (!(v.x >= MIN && v.y >= MIN && v.z >= MIN)) diagnostics.undersized += 1;
  return new V3(Math.max(v.x, MIN), Math.max(v.y, MIN), Math.max(v.z, MIN));
}

function add(sb: SlotBuild, shape: Shape, size: V3, cf: CF, look: Look, opts: PartOptions = {}): PartSpec {
  const s = clampSize(size);
  const part: PartSpec = {
    name: opts.name ?? sb.slot,
    slot: sb.slot,
    shape,
    size: s,
    cf,
    look,
    transparency: opts.transparency ?? look.transparency ?? 0,
    castShadow: opts.shadow ?? Math.max(s.x, s.y, s.z) > 0.35,
    cut: opts.cut === true,
    paintZone: opts.paint,
    glow: opts.glow === true,
    cover: false,
  };
  sb.parts.push(part);
  sb.home.set(part, cf);
  return part;
}

export function box(sb: SlotBuild, size: V3, cf: CF, look: Look, opts?: PartOptions): PartSpec {
  return add(sb, "Block", size, cf, look, opts);
}

/** Cylinder of `length` along `dir`, centred at `p`. */
export function cyl(sb: SlotBuild, p: V3, dir: V3, length: number, diameter: number, look: Look, opts?: PartOptions): PartSpec {
  return add(sb, "Cylinder", new V3(length, diameter, diameter), axisCFrame(p, dir), look, opts);
}

export function ball(sb: SlotBuild, p: V3, diameter: number, look: Look, opts?: PartOptions): PartSpec {
  return add(sb, "Ball", new V3(diameter, diameter, diameter), CF.at(p), look, opts);
}

export function wedge(sb: SlotBuild, size: V3, cf: CF, look: Look, opts?: PartOptions): PartSpec {
  return add(sb, "Wedge", size, cf, look, opts);
}

/** A box that straddles the cutaway plane (x = 0) is split so the cutaway can hide the +X half. */
export function splitBox(sb: SlotBuild, size: V3, center: V3, look: Look, opts: PartOptions = {}): PartSpec[] {
  const x0 = center.x - size.x / 2;
  const x1 = center.x + size.x / 2;
  if (x0 >= -1e-6) return [box(sb, size, CF.at(center), look, { ...opts, cut: true })];
  if (x1 <= 1e-6) return [box(sb, size, CF.at(center), look, opts)];
  return [
    box(sb, new V3(-x0, size.y, size.z), CF.at(x0 / 2, center.y, center.z), look, { ...opts, cut: false }),
    box(sb, new V3(x1, size.y, size.z), CF.at(x1 / 2, center.y, center.z), look, { ...opts, cut: true }),
  ];
}

/** Tube through `points` (segments plus ball joints at the bends). */
export function pipe(sb: SlotBuild, points: V3[], diameter: number, look: Look, opts?: PartOptions): PartSpec[] {
  const out: PartSpec[] = [];
  for (let i = 0; i < points.length - 1; i++) {
    const a = points[i];
    const b = points[i + 1];
    const d = b.sub(a);
    const length = d.magnitude;
    if (length > 1e-4) out.push(cyl(sb, a.add(b).div(2), d, length, diameter, look, opts));
    if (i > 0) out.push(ball(sb, a, diameter, look, opts));
  }
  return out;
}

/** A bolt seated at `seat` that backs out along `axis`; registered as a fastener. */
export function bolt(sb: SlotBuild, seat: V3, axis: V3, diameter: number, style?: string, look?: Look): Fastener {
  const dir = axis.unit;
  const l = look ?? LOOKS.darkSteel;
  const parts: PartSpec[] = [];
  const headHeight = diameter * 0.7;
  if (style === "Studs") {
    parts.push(cyl(sb, seat.add(dir.mul(diameter * 0.9)), dir, diameter * 1.8, diameter * 0.55, LOOKS.steel, { name: "Stud", shadow: false }));
    parts.push(cyl(sb, seat.add(dir.mul(headHeight * 0.5)), dir, headHeight, diameter * 1.25, l, { name: "Nut", shadow: false }));
  } else {
    parts.push(cyl(sb, seat.add(dir.mul(headHeight * 0.5)), dir, headHeight, diameter * 1.2, l, { name: "Bolt", shadow: false }));
  }
  // Structural fasteners get a hardened washer; on small bolts it would be too small to see.
  if (diameter >= 0.05) {
    parts.push(cyl(sb, seat.add(dir.mul(0.004)), dir, 0.006, diameter * 1.7, LOOKS.steel, { name: "Washer", shadow: false }));
  }
  const fastener: Fastener = { parts, seat, axis: dir, length: diameter * 3 };
  sb.fasteners.push(fastener);
  return fastener;
}

/** Registers parts that thread in themselves (spark and glow plugs) as a fastener. */
export function fastener(sb: SlotBuild, parts: PartSpec[], axis: V3, length: number): Fastener {
  const seat = (sb.home.get(parts[0]) as CF).position;
  const f: Fastener = { parts, seat, axis: axis.unit, length };
  sb.fasteners.push(f);
  return f;
}

/** Bolts evenly spaced on a circle around a flange; `axis` is the direction they back out along. */
export function boltCircle(
  sb: SlotBuild,
  center: V3,
  axis: V3,
  radius: number,
  count: number,
  diameter: number,
  style?: string,
  phase = 0,
): void {
  const f = axisCFrame(center, axis);
  for (let k = 0; k < count; k++) {
    const a = phase + (k * 2 * Math.PI) / count;
    const p = center.add(f.upVector.mul(Math.cos(a)).add(f.lookVector.mul(Math.sin(a))).mul(radius));
    bolt(sb, p, axis, diameter, style);
  }
}

/**
 * Flange bolts along each row of ports (ports facing the same way share a
 * flange): one between neighbouring ports and one past each end, alternating
 * above and below the ports, tightened from the centre outward.
 */
export function flangeBolts(sb: SlotBuild, ports: CF[], offset: number, diameter: number, style?: string): void {
  const keys: string[] = [];
  const rows = new Map<string, CF[]>();
  for (const port of ports) {
    if (!port) continue;
    const v = port.lookVector;
    const key = `${v.x.toFixed(2)},${v.y.toFixed(2)},${v.z.toFixed(2)}`;
    if (!rows.has(key)) {
      rows.set(key, []);
      keys.push(key);
    }
    (rows.get(key) as CF[]).push(port);
  }
  for (const key of keys) {
    const row = (rows.get(key) as CF[]).slice().sort((a, b) => a.position.z - b.position.z);
    const first = row[0].position;
    const last = row[row.length - 1].position;
    const pitch = row.length > 1 ? (last.z - first.z) / (row.length - 1) : offset * 2;
    const up = row[0].upVector;
    const mid = (first.z + last.z) / 2;
    const seats: V3[] = [];
    for (let k = 0; k <= row.length; k++) {
      const z = first.z - pitch / 2 + k * pitch;
      const sign = k % 2 === 0 ? 1 : -1;
      seats.push(new V3(first.x, first.y, z).add(up.mul(sign * offset)));
    }
    seats.sort((a, b) => Math.abs(a.z - mid) - Math.abs(b.z - mid));
    for (const seat of seats) bolt(sb, seat, row[0].lookVector, diameter, style);
  }
}

/** Hose clamp: a band around a pipe end with its tightening screw on top. */
export function clamp(sb: SlotBuild, center: V3, dir: V3, pipeDiameter: number): void {
  cyl(sb, center, dir, 0.04, pipeDiameter * 1.12, LOOKS.steel, { name: "Clamp", shadow: false });
  const x = dir.unit;
  const up = Math.abs(x.y) < 0.9 ? V3.Y.sub(x.mul(x.y)).unit : V3.X;
  bolt(sb, center.add(up.mul(pipeDiameter * 0.56)), up, 0.025, "Bolts", LOOKS.steel);
}

export function mover(sb: SlotBuild, part: PartSpec, spec: MoverSpec): void {
  sb.movers.push({ ...spec, part } as Mover);
}

export function anchor(sb: SlotBuild, name: string, cf: CF): void {
  sb.anchors[name] = cf;
}

/** Text plate (e.g. the engine's name cast into a cover). */
export function label(part: PartSpec, face: "Right" | "Top", text: string, color: RGB): void {
  part.label = { face, text, color };
}

/** Same look with another colour. */
export function tinted(base: Look, color: RGB): Look {
  return { ...base, color };
}
