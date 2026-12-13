// Shared helpers for the slot builders.

import type { EngineDef } from "../../data/engines";
import type { PartDef } from "../../data/parts";
import { PAINT_BY_ID } from "../../data/progression";
import * as Geo from "../engineGeometry";
import type { Bank, Cylinder, Layout } from "../engineGeometry";
import { CF, V3 } from "../math3d";
import { LOOKS, finishLook, tinted, type Look, type RGB } from "../parts";
import type { PlanData } from "../plan";

export interface Ctx {
  engine: EngineDef;
  g: Layout;
  plan: PlanData;
  part: PartDef;
  installed: Record<string, string>;
}

export const L = LOOKS;
export const X = V3.X;
export const Y = V3.Y;
export const Z = V3.Z;
export const TAU = 2 * Math.PI;
export const v = (x: number, y: number, z: number): V3 => new V3(x, y, z);
export const rad = (deg: number): number => (deg * Math.PI) / 180;

export function paintColor(id: string | undefined): RGB {
  const entry = id && Object.prototype.hasOwnProperty.call(PAINT_BY_ID, id) ? PAINT_BY_ID[id] : undefined;
  return entry ? entry.rgb : [165, 168, 172];
}

export { tinted };

export function blockLook(ctx: Ctx): Look {
  const finish = ctx.part.visual?.finish;
  if (finish) return finishLook(finish, L.castIron);
  return ctx.engine.visual?.blockMaterial === "Aluminum" ? L.castAluminum : L.castIron;
}

export function finishOf(ctx: Ctx, fallback: Look): Look {
  return finishLook(ctx.part.visual?.finish, fallback);
}

/** Stand adapter plate on the rear face: width, height and plate z. */
export function adapterPlate(g: Layout, d: PlanData): [number, number, number] {
  const w = g.isRotary ? d.housingHalfX * 1.6 : g.crankcaseWidth * 0.7;
  const h = g.isRotary ? d.housingHalfY * 1.4 : (g.deck - d.blockBottom) * 0.6;
  return [w, h, g.zRear + 0.06];
}

export function headBox(ctx: Ctx, bank: Bank, along0: number, height: number): [V3, CF, number] {
  const g = ctx.g;
  const length = bank.zMax - bank.zMin + g.bore * 0.3;
  const zc = (bank.zMin + bank.zMax) / 2;
  const center = bank.axis.mul(along0 + height / 2).add(v(0, 0, zc));
  return [center, frameOf(center, bank.axis, Z), length];
}

// Local copy of Parts.frame to avoid a cycle in imports of builders.
function frameOf(p: V3, up: V3, forward: V3): CF {
  const y = up.unit;
  const zRaw = forward.sub(y.mul(forward.dot(y)));
  const z = zRaw.magnitude > 1e-6 ? zRaw.unit : y.cross(V3.X).unit;
  const x = y.cross(z);
  return CF.fromMatrix(p, x, y, z);
}

/**
 * Valve stem geometry for one side of a bank: the stem axis (from the seat
 * upward, leaning outward), the seat's offset along `side` and the stem
 * length. Shared by the valvetrain and the cams so lobes sit on the stems.
 */
export function valveAxis(g: Layout, d: PlanData, axis: V3, side: V3, exhaust: boolean): [V3, number, number] {
  const sideSign = exhaust ? 1 : -1;
  const lean = rad(g.isDiesel ? 4 : 20);
  const axisUp = axis.mul(Math.cos(lean)).add(side.mul(sideSign * Math.sin(lean))).unit;
  return [axisUp, sideSign * g.bore * 0.2, d.headHeight * 0.9];
}

/**
 * Cam lobe direction at crank angle 0 such that, turning at half crank speed,
 * the lobe points along `pointAt` exactly when valveLift peaks for that valve.
 */
export function lobeDirection(c: Cylinder, exhaust: boolean, pointAt: V3): V3 {
  const open = exhaust ? Geo.EXHAUST_OPEN : Geo.INTAKE_OPEN;
  const close = exhaust ? Geo.EXHAUST_CLOSE : Geo.INTAKE_CLOSE;
  const peak = c.fire + rad((open + close) / 2);
  const a = Math.atan2(pointAt.x, pointAt.y) - peak / 2;
  return v(Math.sin(a), Math.cos(a), 0);
}

/** Block-mounted (OHV) camshaft centre. */
export function ohvCamCenter(g: Layout): V3 {
  return v(0, g.crankRadius + g.bore * 0.75, 0);
}

export function pushrodTop(g: Layout, d: PlanData, c: Cylinder): V3 {
  return c.axis
    .mul(g.deck + d.headHeight)
    .sub(c.side.mul(g.bore * 0.1))
    .add(v(0, 0, c.z));
}

/**
 * Overhead camshaft axes of a bank (point at z = 0). DOHC cams sit on their
 * valve rows' stem lines with the base circle touching the stem tips; a SOHC
 * cam sits on the bank centreline and works both rows.
 */
export function camAxes(ctx: Ctx, bank: Bank): { point: V3; exhaust?: boolean }[] {
  const g = ctx.g;
  const d = ctx.plan;
  if (g.cams === "DOHC") {
    return [false, true].map((exhaust) => {
      const [axisUp, seat, stem] = valveAxis(g, d, bank.axis, bank.side, exhaust);
      const point = bank.axis
        .mul(g.deck + 0.012)
        .add(bank.side.mul(seat))
        .add(axisUp.mul(stem + g.bore * 0.1));
      return { point, exhaust };
    });
  }
  if (g.cams === "SOHC") return [{ point: bank.axis.mul(g.deck + 0.012 + d.headHeight + g.bore * 0.06), exhaust: undefined }];
  return [];
}

/** Charge piping route between two flanges with a margin out of each. */
export function route(a: CF, b: CF, margin: number): V3[] {
  const pa = a.position;
  const pb = b.position;
  const p1 = pa.add(a.lookVector.mul(margin));
  const p4 = pb.add(b.lookVector.mul(margin));
  const p2 = v(p1.x, p1.y, p4.z);
  const p3 = v(p1.x, p4.y, p4.z);
  return [pa, p1, p2, p3, p4, pb];
}

/** Exhaust sources: turbine outlets of the last stage, else manifold collectors. */
export function exhaustSources(d: PlanData): CF[] {
  if (d.turbos.length > 0) return d.turbos.filter((t) => t.role !== "HP").map((t) => t.turbineOut);
  return d.collectors.slice();
}

/** Rotor count or cylinder count. */
export function portCount(g: Layout): number {
  return g.isRotary ? Geo.rotorList(g).length : Geo.cylinderList(g).length;
}
