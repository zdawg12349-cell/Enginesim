// Bottom end: block, crankshaft, main bearings, connecting rods, pistons
// (and the rotary equivalents: plates, eccentric shaft, rotors).

import { cylinderList, rotorList, type Layout } from "../engineGeometry";
import { CF, V3 } from "../math3d";
import * as P from "../parts";
import type { Look, PartSpec, SlotBuild } from "../parts";
import type { PlanData } from "../plan";
import { L, TAU, X, Y, Z, adapterPlate, blockLook, finishOf, rad, v, type Ctx } from "./common";

/** The block bolts to the stand adapter through the plate. */
function standBolts(sb: SlotBuild, g: Layout, d: PlanData): void {
  const [w, h, zPlate] = adapterPlate(g, d);
  for (const [cx, cy] of [
    [-1, 1],
    [1, -1],
    [1, 1],
    [-1, -1],
  ]) {
    const seat = v(cx * w * 0.28, cy * h * 0.4, zPlate + 0.03);
    P.bolt(sb, seat, Z, 0.07, "Bolts");
  }
}

export function buildBlock(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  const look = blockLook(ctx);
  const opts = { name: "Block", paint: "Block" };
  sb.approach = Y;
  standBolts(sb, g, d);
  if (g.isRotary) {
    // End plates and intermediate plates around the rotor housings.
    const rotors = rotorList(g);
    const plates: number[] = [g.zFront + d.plate / 2];
    for (let i = 1; i <= rotors.length - 1; i++) plates.push(g.zFront + d.plate / 2 + i * (g.rotorWidth + d.plate));
    plates.push(g.zRear - d.plate / 2);
    for (const z of plates) {
      P.splitBox(sb, v(d.housingHalfX * 2.3, d.housingHalfY * 2.15, d.plate), v(0, 0, z), look, opts);
    }
    // Tension bolt heads on the front plate.
    for (const sx of [-1, 1]) {
      for (const sy of [-1, 0, 1]) {
        const p = v(sx * d.housingHalfX * 0.95, sy * d.housingHalfY * 0.8, g.zFront);
        P.bolt(sb, p, Z.neg(), 0.06, "Bolts");
      }
    }
    return;
  }
  const r = g.crankRadius;
  const b = g.bore;
  const lowerTop = r * 0.35 + b * 0.25;
  // Lower crankcase (split for the cutaway).
  const lowerHeight = lowerTop - d.blockBottom;
  P.splitBox(sb, v(g.crankcaseWidth, lowerHeight, g.length), v(0, (lowerTop + d.blockBottom) / 2, 0), look, opts);
  // Cylinder barrels per bank.
  for (const bank of g.banks) {
    const length = bank.zMax - bank.zMin + b * 0.3;
    const zc = (bank.zMin + bank.zMax) / 2;
    const inner = lowerTop * 0.6;
    const height = g.deck - inner;
    if (g.banks.length === 1) {
      P.splitBox(sb, v(d.blockWidth, height, length), v(0, inner + height / 2, zc), look, opts);
    } else {
      const center = bank.axis.mul(inner + height / 2).add(v(0, 0, zc));
      const cf = P.frame(center, bank.axis, Z);
      P.box(sb, v(d.blockWidth, height, length), cf, look, { ...opts, cut: center.x > 0 });
    }
    // Dark bore openings at the deck (pistons show through at TDC).
    for (const ci of bank.cylinders) {
      const c = g.cylinders[ci];
      const p = v(0, 0, c.z).add(c.axis.mul(g.deck + 0.0015));
      P.cyl(sb, p, c.axis, 0.002, b * 0.98, L.bore, { name: "Bore", cut: p.x > 0.05, shadow: false });
    }
    // Side ribs and core plugs on the outer faces.
    const count = Math.max(2, bank.cylinders.length);
    for (let k = 1; k <= count; k++) {
      const z = bank.zMin + ((k - 0.5) * (bank.zMax - bank.zMin)) / count;
      for (const sgn of [-1, 1]) {
        const outward = bank.side.mul(sgn);
        const p = bank.axis
          .mul(inner + height * 0.45)
          .add(outward.mul(d.blockWidth / 2 + 0.006))
          .add(v(0, 0, z));
        if (g.banks.length === 1 || (sgn === 1) === bank.phi > 0) {
          P.cyl(sb, p, outward, 0.012, b * 0.28, L.steel, { name: "CorePlug", cut: p.x > 0.05, shadow: false });
        }
      }
    }
  }
  // Valley plate for V engines.
  if (g.architecture === "V") {
    const y = Math.min(g.banks[0].axis.y, g.banks[1].axis.y) * g.deck * 0.72;
    const width = Math.abs(g.banks[1].axis.x) * g.deck * 1.1;
    P.box(sb, v(width, 0.05, g.length * 0.92), CF.at(0, y, 0), look, { name: "Valley" });
  }
  // Rear face plate (meets the stand adapter) and the cast label.
  const rear = P.box(
    sb,
    v(g.crankcaseWidth * 0.9, lowerHeight * 0.9, 0.04),
    CF.at(0, (lowerTop + d.blockBottom) / 2, g.zRear + 0.02),
    look,
    { name: "RearFace" },
  );
  rear.cut = false;
  const label = ctx.engine.visual?.label;
  if (label) {
    const face = P.box(
      sb,
      v(0.01, lowerHeight * 0.32, Math.min(g.length * 0.5, 1.6)),
      CF.at(g.crankcaseWidth / 2 + 0.006, (lowerTop + d.blockBottom) / 2, 0),
      look,
      { name: "Casting", cut: true, paint: "Block" },
    );
    P.label(face, "Right", label, [40, 40, 44]);
  }
}

export function buildCrank(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const look = finishOf(ctx, L.forged);
  sb.approach = Y.neg();
  sb.internal = true;
  const spin = (part: PartSpec): void =>
    P.mover(sb, part, { kind: "spin", source: "crank", center: V3.zero, axis: Z, ratio: 1 });
  if (g.isRotary) {
    spin(P.cyl(sb, V3.zero, Z, g.length + 0.5, g.rotorRadius * 0.28, look, { name: "EccentricShaft" }));
    for (const rotor of rotorList(g)) {
      const a = rotor.phase;
      const p = v(Math.sin(a) * g.eccentricity, Math.cos(a) * g.eccentricity, rotor.z);
      spin(P.cyl(sb, p, Z, g.rotorWidth * 0.92, g.rotorRadius * 0.62, look, { name: "Lobe" }));
    }
    spin(P.cyl(sb, v(0, 0, g.zFront - 0.12), Z, 0.22, g.rotorRadius * 0.2, look));
    return;
  }
  const b = g.bore;
  const r = g.crankRadius;
  const journalD = b * 0.58;
  // Main journals and the nose/flange.
  for (const z of g.journals) spin(P.cyl(sb, v(0, 0, z), Z, g.spacing * 0.2, journalD, look, { name: "Journal" }));
  spin(P.cyl(sb, v(0, 0, g.journals[0] - 0.16), Z, 0.3, journalD * 0.7, look, { name: "Snout" }));
  spin(P.cyl(sb, v(0, 0, g.journals[g.journals.length - 1] + 0.06), Z, 0.05, journalD * 1.6, look, { name: "Flange" }));
  // Throws: pin, two cheeks and counterweights per cylinder.
  const pinLength = g.spacing * (g.banks.length === 2 ? 0.36 : 0.44);
  const cheek = g.spacing * 0.12;
  for (const c of cylinderList(g)) {
    const a = c.pin;
    const dir = v(Math.sin(a), Math.cos(a), 0);
    const pinCenter = dir.mul(r).add(v(0, 0, c.z));
    spin(P.cyl(sb, pinCenter, Z, pinLength, b * 0.48, look, { name: "CrankPin" }));
    for (const sgn of [-1, 1]) {
      const z = c.z + sgn * (pinLength / 2 + cheek / 2);
      const webCenter = dir.mul(r * 0.5).add(v(0, 0, z));
      spin(P.box(sb, v(b * 0.62, r + b * 0.55, cheek), P.frame(webCenter, dir, Z), look, { name: "Web" }));
      const cwCenter = dir.neg().mul(r * 0.62).add(v(0, 0, z));
      spin(P.box(sb, v(b * 1.05, r * 0.75, cheek), P.frame(cwCenter, dir, Z), look, { name: "Counterweight" }));
    }
  }
}

export function buildBearings(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  sb.approach = Y.neg();
  sb.internal = true;
  const id = ctx.part.id;
  const shellLook: Look = id.includes("coated") ? L.graphite : id.includes("trimetal") ? L.bronze : L.copper;
  if (g.isRotary) {
    g.journals.forEach((z, i) => {
      P.cyl(sb, v(0, 0, z), Z, 0.08, g.rotorRadius * 0.36, shellLook, { name: "MainBearing" });
      // Stationary gear flange bolts on the end plates.
      const outward = i === 0 ? Z.neg() : Z;
      P.boltCircle(sb, v(0, 0, z).add(outward.mul(0.045)), outward, g.rotorRadius * 0.26, 3, 0.035);
    });
    return;
  }
  const b = g.bore;
  const capLook = finishOf(ctx, L.castIron);
  const girdle = id === "bearings_girdle";
  const capY = -b * 0.42;
  for (const z of g.journals) {
    P.cyl(sb, v(0, 0, z), Z, g.spacing * 0.17, b * 0.64, shellLook, { name: "Shell" });
    P.box(sb, v(b * 1.25, b * 0.34, g.spacing * 0.22), CF.at(0, capY, z), capLook, { name: "Cap" });
    for (const sx of [-1, 1]) P.bolt(sb, v(sx * b * 0.44, capY - b * 0.17, z), Y.neg(), b * 0.13, "Bolts");
  }
  if (girdle) {
    const j0 = g.journals[0];
    const j1 = g.journals[g.journals.length - 1];
    P.box(sb, v(b * 1.4, b * 0.12, j1 - j0 + g.spacing * 0.3), CF.at(0, capY - b * 0.24, (j0 + j1) / 2), L.billet, {
      name: "Girdle",
    });
  }
}

export function buildRods(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  sb.approach = Y;
  sb.internal = true;
  const look = finishOf(ctx, L.forged);
  if (g.isRotary) {
    // Rotor bearings ride on the eccentric lobes (move with the rotor).
    for (const rotor of rotorList(g)) {
      const ring = P.cyl(sb, V3.zero, Z, g.rotorWidth * 0.96, g.rotorRadius * 0.66, L.bronze, { name: "RotorBearing" });
      P.mover(sb, ring, { kind: "rotor", rotor: rotor.index, offset: CF.angles(0, rad(90), 0) });
    }
    return;
  }
  const b = g.bore;
  const l = g.rodLength;
  const hBeam = ctx.part.id.includes("hbeam");
  const width = g.banks.length === 2 ? g.spacing * 0.3 : g.spacing * 0.36;
  for (const c of cylinderList(g)) {
    const attach = (part: PartSpec, offset: CF): void => P.mover(sb, part, { kind: "rod", cyl: c.index, offset });
    const beamLength = l * 0.78;
    if (hBeam) {
      for (const sx of [-1, 1]) {
        const off = CF.at(sx * b * 0.07, 0, 0);
        attach(P.box(sb, v(b * 0.05, beamLength, width * 0.8), off, look, { name: "Beam" }), off);
      }
    } else {
      attach(P.box(sb, v(b * 0.2, beamLength, width * 0.35), CF.identity, look, { name: "Beam" }), CF.identity);
      for (const sz of [-1, 1]) {
        const off = CF.at(0, 0, sz * width * 0.38);
        attach(P.box(sb, v(b * 0.2, beamLength, width * 0.12), off, look, { name: "Flange" }), off);
      }
    }
    const bigOff = CF.at(0, -l / 2, 0).mul(CF.angles(0, rad(90), 0));
    attach(P.cyl(sb, V3.zero, X, width, b * 0.68, look, { name: "BigEnd" }), bigOff);
    const smallOff = CF.at(0, l / 2, 0).mul(CF.angles(0, rad(90), 0));
    attach(P.cyl(sb, V3.zero, X, width * 0.9, b * 0.36, look, { name: "SmallEnd" }), smallOff);
    const capOff = CF.at(0, -l / 2 - b * 0.3, 0);
    attach(P.box(sb, v(b * 0.72, b * 0.16, width), capOff, look, { name: "RodCap" }), capOff);
    for (const sx of [-1, 1]) {
      const boltOff = CF.at(sx * b * 0.26, -l / 2 - b * 0.4, 0).mul(CF.angles(0, 0, rad(90)));
      attach(P.cyl(sb, V3.zero, X, b * 0.1, b * 0.11, L.darkSteel, { name: "RodBolt", shadow: false }), boltOff);
    }
  }
}

function rotorTriangle(sb: SlotBuild, g: Layout, rotorIndex: number, look: Look): void {
  const R = g.rotorRadius * 0.97;
  const s = R * Math.sqrt(3);
  const h = 1.5 * R;
  const w = g.rotorWidth * 0.98;
  // Two mirrored wedges form the triangular rotor.
  const right = CF.fromMatrix(v(s / 4, R / 4, 0), Z, Y, X.neg());
  const left = CF.fromMatrix(v(-s / 4, R / 4, 0), Z.neg(), Y, X);
  for (const off of [right, left]) {
    const part = P.wedge(sb, v(w, h, s / 2), off, look, { name: "Rotor" });
    P.mover(sb, part, { kind: "rotor", rotor: rotorIndex, offset: off });
  }
  // Combustion recesses on each flank.
  for (let k = 0; k <= 2; k++) {
    const a = Math.PI + (k * TAU) / 3;
    const p = v(Math.sin(a), Math.cos(a), 0).mul(R * 0.5 + 0.004);
    const off = P.frame(p, v(Math.sin(a), Math.cos(a), 0), Z);
    const recess = P.box(sb, v(R * 0.45, 0.006, w * 0.5), off, L.graphite, { name: "Recess", shadow: false });
    P.mover(sb, recess, { kind: "rotor", rotor: rotorIndex, offset: off });
  }
}

export function buildPistons(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  sb.approach = Y;
  sb.internal = true;
  const visual = ctx.part.visual ?? {};
  if (g.isRotary) {
    for (const rotor of rotorList(g)) rotorTriangle(sb, g, rotor.index, finishOf(ctx, L.castIron));
    return;
  }
  const b = g.bore;
  const look = finishOf(ctx, L.castAluminum);
  const skirtLook = visual.finish === "Coated" ? L.coated : look;
  const crown: string = visual.crown ?? (g.isDiesel ? "Bowl" : "Flat");
  const ch = g.compressionHeight;
  const pl = g.pistonLength;
  for (const c of cylinderList(g)) {
    const attach = (part: PartSpec, offset: CF): void => P.mover(sb, part, { kind: "piston", cyl: c.index, offset });
    // Body (top portion is the crown land, lower part the skirt).
    const up = CF.angles(0, 0, rad(90)); // cylinder X axis -> piston Y axis
    const landH = ch * 0.75;
    attach(P.cyl(sb, V3.zero, Y, landH, b * 0.985, look, { name: "Crown" }), CF.at(0, ch - landH / 2, 0).mul(up));
    const skirtH = pl - landH;
    attach(P.cyl(sb, V3.zero, Y, skirtH, b * 0.95, skirtLook, { name: "Skirt" }), CF.at(0, ch - landH - skirtH / 2, 0).mul(up));
    // Ring grooves.
    for (let k = 1; k <= 3; k++) {
      attach(
        P.cyl(sb, V3.zero, Y, b * 0.018, b * 0.99, L.darkSteel, { name: "Ring", shadow: false }),
        CF.at(0, ch - b * 0.05 - k * b * 0.055, 0).mul(up),
      );
    }
    // Crown shape.
    if (crown === "Dome") {
      attach(P.cyl(sb, V3.zero, Y, b * 0.06, b * 0.62, look, { name: "Dome", shadow: false }), CF.at(0, ch + b * 0.03, 0).mul(up));
    } else if (crown === "Dish" || crown === "Bowl") {
      attach(
        P.cyl(sb, V3.zero, Y, 0.003, b * (crown === "Bowl" ? 0.5 : 0.7), L.graphite, { name: "Bowl", shadow: false }),
        CF.at(0, ch + 0.0015, 0).mul(up),
      );
    }
    // Wrist pin.
    attach(P.cyl(sb, V3.zero, Z, b * 0.8, b * 0.24, L.steel, { name: "WristPin", shadow: false }), CF.angles(0, rad(90), 0));
  }
}
