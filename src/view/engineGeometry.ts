// Engine layout and kinematics in model space (1 unit = 0.2 m), shared by the
// 3D model builder, the running animation and the tests.
//
// Model space: the crankshaft runs along Z with the timing end (front) at
// -Z, +Y is up and +X is the exhaust side of an inline engine. Angles in the
// crank plane are measured from +Y toward +X.
//
// Crank phasing: cylinder i fires (piston at firing TDC) when the crank angle
// equals F_i, its slot in the firing order (720 degrees / N apart for a
// four-stroke). With the cylinder axis at bank angle phi_i, its crank pin
// sits at alpha_i = phi_i - F_i, so pin and bore line up exactly at F_i. The
// same rule covers inline, V and boxer engines (shared or split pins fall out
// of it), which keeps the animation, firing events and sound in step.
//
// A rotary's eccentric shaft lobes are phased 360/N apart; each rotor turns
// at a third of shaft speed and orbits the shaft axis at the eccentricity.

import type { EngineDef } from "../data/engines";
import { clamp } from "../util/math";
import { CF, V3, deg } from "./math3d";

export const STUDS_PER_MM = 1 / 200;
const S = STUDS_PER_MM;
const TAU = 2 * Math.PI;

export interface Cylinder {
  index: number; // 1-based, as in the firing order
  bank: number; // 1-based
  z: number;
  phi: number;
  axis: V3;
  side: V3;
  pin: number;
  fire: number;
}

export interface Bank {
  index: number;
  phi: number;
  axis: V3;
  side: V3;
  zMin: number;
  zMax: number;
  cylinders: number[];
}

export interface Rotor {
  index: number;
  z: number;
  phase: number;
}

export interface Layout {
  engineId: string;
  architecture: string;
  isRotary: boolean;
  isDiesel: boolean;
  /** Indexed by cylinder number (index 0 unused). */
  cylinders: Cylinder[];
  banks: Bank[];
  /** Indexed by rotor number (index 0 unused). */
  rotors: Rotor[];
  bore: number;
  stroke: number;
  crankRadius: number;
  rodLength: number;
  compressionHeight: number;
  pistonLength: number;
  deck: number;
  headHeight: number;
  spacing: number;
  length: number;
  zFront: number;
  zRear: number;
  sumpDepth: number;
  crankcaseWidth: number;
  journals: number[];
  cycle: number;
  eccentricity: number;
  rotorRadius: number;
  rotorWidth: number;
  valvesPerCylinder: number;
  cams: string;
}

/** Cylinders that exist, in cylinder-number order. */
export function cylinderList(g: Layout): Cylinder[] {
  return g.cylinders.filter((c) => c !== undefined);
}

export function rotorList(g: Layout): Rotor[] {
  return g.rotors.filter((r) => r !== undefined);
}

export function axisOf(phi: number): V3 {
  return new V3(Math.sin(phi), Math.cos(phi), 0);
}

function sideOf(phi: number): V3 {
  // Perpendicular to the axis in the crank plane, toward the exhaust:
  // outboard for V and boxer banks, +X for an upright inline.
  const t = new V3(Math.cos(phi), -Math.sin(phi), 0);
  return phi < -1e-6 ? t.neg() : t;
}

export function wrap(angle: number, period: number): number {
  return angle - period * Math.floor(angle / period);
}

export interface GeometrySpec {
  bore?: number;
  stroke?: number;
}

export function layout(engine: EngineDef, spec?: GeometrySpec): Layout {
  const isRotary = engine.architecture === "Rotary";
  const bore = (spec?.bore ?? engine.bore ?? 80) * S;
  const stroke = (spec?.stroke ?? engine.stroke ?? 80) * S;
  let rodLength = (engine.rodLength ?? (engine.stroke ?? 80) * 1.65) * S;
  if (spec?.stroke !== undefined && engine.stroke !== undefined && engine.rodLength !== undefined) {
    // Stroker kits keep the deck height: the rod shortens by half the extra stroke.
    rodLength = (engine.rodLength - (spec.stroke - engine.stroke) / 2) * S;
  }
  const spacing = (engine.boreSpacing ?? (engine.bore ?? 80) * 1.12) * S;
  const n = engine.cylinders;
  const g: Layout = {
    engineId: engine.id,
    architecture: engine.architecture,
    isRotary,
    isDiesel: engine.fuel === "Diesel",
    cylinders: [],
    banks: [],
    rotors: [],
    bore,
    stroke,
    crankRadius: stroke / 2,
    rodLength,
    compressionHeight: bore * 0.36,
    pistonLength: bore * 0.72,
    deck: 0,
    headHeight: 0,
    spacing,
    length: 0,
    zFront: 0,
    zRear: 0,
    sumpDepth: 0,
    crankcaseWidth: 0,
    journals: [],
    cycle: isRotary ? TAU : 2 * TAU,
    eccentricity: 0,
    rotorRadius: 0,
    rotorWidth: 0,
    valvesPerCylinder: engine.valvesPerCylinder ?? 4,
    cams: engine.cams ?? "DOHC",
  };

  if (isRotary) {
    const rotor = engine.rotor as { eccentricity: number; generatingRadius: number; width: number };
    g.eccentricity = rotor.eccentricity * S;
    g.rotorRadius = rotor.generatingRadius * S;
    g.rotorWidth = rotor.width * S;
    // A rotary has no bore or stroke: `bore` becomes the characteristic size
    // that scales shared hardware and the eccentric throw plays the crank radius.
    g.bore = g.rotorRadius * 0.9;
    g.stroke = g.eccentricity * 2;
    g.crankRadius = g.eccentricity;
    const plate = g.rotorWidth * 0.55;
    const pitch = g.rotorWidth + plate;
    g.length = n * pitch + plate;
    g.zFront = -g.length / 2;
    g.zRear = g.length / 2;
    engine.firingOrder.forEach((rotorIndex, i) => {
      const z = g.zFront + plate + (rotorIndex - 1) * pitch + g.rotorWidth / 2;
      g.rotors[rotorIndex] = { index: rotorIndex, z, phase: (i * TAU) / n };
    });
    g.deck = g.rotorRadius + g.eccentricity;
    g.sumpDepth = g.rotorRadius + g.eccentricity * 3;
    g.crankcaseWidth = (g.rotorRadius + g.eccentricity * 2) * 2;
    g.headHeight = 0;
    g.journals = [g.zFront - plate * 0.5, g.zRear + plate * 0.5];
    g.banks = [{ index: 1, phi: 0, axis: V3.Y, side: V3.X, zMin: g.zFront, zMax: g.zRear, cylinders: [] }];
    return g;
  }

  g.deck = g.crankRadius + rodLength + g.compressionHeight + 0.6 * S;
  g.headHeight = bore * (engine.cams === "OHV" ? 0.72 : engine.fuel === "Diesel" ? 1.05 : 0.95);
  g.sumpDepth = g.crankRadius + bore * 0.42;

  const bankAngle = ((engine.bankAngle ?? 0) * Math.PI) / 180;
  const bankCount = engine.architecture === "Inline" ? 1 : 2;
  const bankOf = engine.bankOf ?? [];
  const phis = bankCount === 1 ? [0] : [-bankAngle / 2, bankAngle / 2];
  // Bank 2 is staggered rearward so opposed rods sit side by side.
  const stagger = bankCount === 2 ? spacing * 0.42 : 0;
  const perBank: number[][] = [];
  for (let b = 0; b < bankCount; b++) perBank.push([]);
  for (let i = 1; i <= n; i++) {
    const b = bankCount === 1 ? 1 : (bankOf[i - 1] ?? (i % 2 === 1 ? 1 : 2));
    perBank[b - 1].push(i);
  }
  const maxPerBank = Math.max(...perBank.map((list) => list.length));
  const cylinderSpan = maxPerBank * spacing + stagger;
  g.length = cylinderSpan + bore * 0.5;
  g.zFront = -g.length / 2;
  g.zRear = g.length / 2;

  const fireSlot: number[] = [];
  engine.firingOrder.forEach((cyl, position) => {
    fireSlot[cyl] = (position * (2 * TAU)) / n;
  });

  for (let b = 1; b <= bankCount; b++) {
    const phi = phis[b - 1];
    const bank: Bank = {
      index: b,
      phi,
      axis: axisOf(phi),
      side: sideOf(phi),
      zMin: Infinity,
      zMax: -Infinity,
      cylinders: [],
    };
    perBank[b - 1].forEach((cyl, k) => {
      const z = -cylinderSpan / 2 + (k + 0.5) * spacing + (b === 2 ? stagger : 0);
      const fire = fireSlot[cyl] ?? 0;
      g.cylinders[cyl] = { index: cyl, bank: b, z, phi, axis: bank.axis, side: bank.side, pin: wrap(phi - fire, TAU), fire };
      bank.cylinders.push(cyl);
      bank.zMin = Math.min(bank.zMin, z - spacing / 2);
      bank.zMax = Math.max(bank.zMax, z + spacing / 2);
    });
    g.banks.push(bank);
  }

  // Crankcase width: wide enough for the crank throw and both bank bases.
  let width = g.crankRadius * 2 + bore * 0.9;
  if (bankCount === 2) {
    const spread = Math.abs(Math.sin(bankAngle / 2)) * (g.crankRadius + bore * 0.6) * 2 + bore * 1.2;
    width = Math.max(width, spread);
  }
  g.crankcaseWidth = width;

  // Main journals between throws (one either side of every crank pin group).
  const pinZ = cylinderList(g)
    .map((c) => c.z)
    .sort((a, b) => a - b);
  const groups: number[][] = [];
  for (const z of pinZ) {
    const last = groups[groups.length - 1];
    if (last && z - last[last.length - 1] < spacing * 0.6) last.push(z);
    else groups.push([z]);
  }
  const journals: number[] = [groups[0][0] - spacing * 0.5];
  for (let i = 0; i < groups.length - 1; i++) {
    const a = groups[i][groups[i].length - 1];
    const c = groups[i + 1][0];
    journals.push((a + c) / 2);
  }
  const lastGroup = groups[groups.length - 1];
  journals.push(lastGroup[lastGroup.length - 1] + spacing * 0.5);
  g.journals = journals;
  return g;
}

// ---------------------------------------------------------------------------
// Kinematics
// ---------------------------------------------------------------------------

export function pinPosition(g: Layout, c: Cylinder, theta: number): V3 {
  const a = c.pin + theta;
  return new V3(Math.sin(a) * g.crankRadius, Math.cos(a) * g.crankRadius, c.z);
}

/** Distance from the crank axis to the wrist pin along the cylinder axis. */
export function pistonDistance(g: Layout, c: Cylinder, theta: number): number {
  const beta = c.pin + theta - c.phi;
  const r = g.crankRadius;
  const l = g.rodLength;
  const sinB = Math.sin(beta);
  return r * Math.cos(beta) + Math.sqrt(Math.max(l * l - r * r * sinB * sinB, 0));
}

export function wristPin(g: Layout, c: Cylinder, theta: number): V3 {
  const d = pistonDistance(g, c, theta);
  return new V3(c.axis.x * d, c.axis.y * d, c.z);
}

export function pistonCFrame(g: Layout, c: Cylinder, theta: number): CF {
  const p = wristPin(g, c, theta);
  const right = c.axis.cross(V3.Z);
  return CF.fromMatrix(p, right, c.axis, V3.Z);
}

export function rodCFrame(g: Layout, c: Cylinder, theta: number): [CF, number] {
  const big = pinPosition(g, c, theta);
  const small = wristPin(g, c, theta);
  const dir = small.sub(big);
  const length = dir.magnitude;
  const up = length > 1e-9 ? dir.div(length) : c.axis;
  const right = up.cross(V3.Z);
  return [CF.fromMatrix(big.add(small).div(2), right, up, V3.Z), length];
}

/** Position in the four-stroke cycle (rad, 0 = firing TDC, 0..4pi). */
export function cyclePosition(c: Cylinder, theta: number): number {
  return wrap(theta - c.fire, 2 * TAU);
}

export const EXHAUST_OPEN = 130;
export const EXHAUST_CLOSE = 380;
export const INTAKE_OPEN = 340;
export const INTAKE_CLOSE = 590;

function bump(cycleDeg: number, open: number, close: number): number {
  const span = close - open;
  const x = wrap(cycleDeg - open, 720);
  if (x > span) return 0;
  const s = Math.sin((Math.PI * x) / span);
  return s * s;
}

/** Valve lift fraction (0..1). Wider cams (duration > 1) open earlier and close later. */
export function valveLift(c: Cylinder, theta: number, exhaust: boolean, duration = 1): number {
  const cycleDeg = deg(cyclePosition(c, theta));
  const open = exhaust ? EXHAUST_OPEN : INTAKE_OPEN;
  const close = exhaust ? EXHAUST_CLOSE : INTAKE_CLOSE;
  const mid = (open + close) / 2;
  const half = ((close - open) / 2) * clamp(duration, 0.8, 1.3);
  return bump(cycleDeg, mid - half, mid + half);
}

/** Rotary: rotor centre and rotation about Z. */
export function rotorPose(g: Layout, rotor: Rotor, theta: number): [V3, number] {
  const a = theta + rotor.phase;
  const e = g.eccentricity;
  return [new V3(Math.sin(a) * e, Math.cos(a) * e, rotor.z), a / 3];
}

export function rotorFiring(rotor: Rotor, theta: number): number {
  return wrap(theta + rotor.phase, TAU);
}

/** Rotation by our angle convention (from +Y toward +X) about Z. */
export function spinZ(angle: number): CF {
  return CF.angles(0, 0, -angle);
}
