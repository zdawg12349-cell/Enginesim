// Top end: head gasket, cylinder heads, camshafts, valvetrain, timing drive
// with the covers, and lubrication.

import { cylinderList, rotorList } from "../engineGeometry";
import { CF, V3 } from "../math3d";
import * as P from "../parts";
import type { Look, PartSpec, SlotBuild } from "../parts";
import { partOf } from "../plan";
import {
  L,
  TAU,
  X,
  Y,
  Z,
  camAxes,
  finishOf,
  headBox,
  lobeDirection,
  ohvCamCenter,
  paintColor,
  pushrodTop,
  rad,
  tinted,
  v,
  valveAxis,
  type Ctx,
} from "./common";

export function buildGasket(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  sb.approach = Y;
  const id = ctx.part.id;
  const look: Look = id.includes("copper") ? L.copper : id.includes("mls") ? L.steel : L.graphite;
  if (g.isRotary) {
    // Side seals on both faces of every rotor.
    sb.internal = true;
    const sealLook: Look = id.includes("race") ? L.steel : id.includes("viton") ? L.red : L.darkSteel;
    for (const rotor of rotorList(g)) {
      for (const sz of [-1, 1]) {
        const off = CF.at(0, 0, sz * g.rotorWidth * 0.5).mul(CF.angles(0, rad(90), 0));
        const ring = P.cyl(sb, V3.zero, Z, 0.006, g.rotorRadius * 1.15, sealLook, { name: "SideSeal", shadow: false });
        P.mover(sb, ring, { kind: "rotor", rotor: rotor.index, offset: off });
      }
    }
    return;
  }
  for (const bank of g.banks) {
    const [center, cf, length] = headBox(ctx, bank, g.deck, 0.012);
    P.box(sb, v(d.headWidth * 0.96, 0.012, length), cf, look, {
      name: "Gasket",
      cut: g.banks.length === 2 && center.x > 0,
    });
  }
}

export function buildHead(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  sb.approach = Y;
  const finish = ctx.part.visual?.finish;
  const baseLook = ctx.engine.visual?.blockMaterial === "Iron" && g.isDiesel ? L.castIron : L.castAluminum;
  const look = P.finishLook(finish, baseLook);
  if (g.isRotary) {
    // Trochoid rotor housings.
    for (const rotor of rotorList(g)) {
      P.splitBox(sb, v(d.housingHalfX * 2, d.housingHalfY * 2, g.rotorWidth), v(0, 0, rotor.z), look, {
        name: "RotorHousing",
        paint: "Head",
      });
      // Chrome running surface visible in the cutaway.
      P.box(sb, v(0.01, d.housingHalfY * 1.6, g.rotorWidth * 0.98), CF.at(-d.housingHalfX * 0.02, 0, rotor.z), L.chrome, {
        name: "Trochoid",
        shadow: false,
      });
    }
    sb.explode = Y.mul(0.6);
    return;
  }
  const gasket = partOf(ctx.installed, "HeadGasket");
  const fastenerStyle: string = gasket?.visual?.fasteners ?? "Bolts";
  for (const bank of g.banks) {
    const along0 = g.deck + 0.012;
    const [center, cf, length] = headBox(ctx, bank, along0, d.headHeight);
    const size = v(d.headWidth, d.headHeight, length);
    if (g.banks.length === 1 && bank.phi === 0) {
      P.splitBox(sb, size, center, look, { name: "Head", paint: "Head" });
    } else {
      P.box(sb, size, cf, look, { name: "Head", paint: "Head", cut: center.x > 0 });
    }
    // Port flanges on both sides.
    for (const ci of bank.cylinders) {
      const c = g.cylinders[ci];
      const inPort = d.runnerPorts[ci];
      const exPort = d.exhaustPorts[ci];
      P.cyl(sb, inPort.position.sub(c.side.mul(0.01)), c.side, 0.02, g.bore * 0.5, L.machined, {
        name: "IntakePort",
        cut: inPort.position.x > 0.05,
        shadow: false,
      });
      P.cyl(sb, exPort.position.add(c.side.mul(0.01)), c.side, 0.02, g.bore * 0.45, L.machined, {
        name: "ExhaustPort",
        cut: exPort.position.x > 0.05,
        shadow: false,
      });
    }
    // Head bolts in the factory torque sequence: centre outward, alternating sides.
    const zs: number[] = [];
    const n = bank.cylinders.length;
    for (let k = 0; k <= n; k++) zs.push(bank.zMin + (k * (bank.zMax - bank.zMin)) / n);
    const mid = (bank.zMin + bank.zMax) / 2;
    zs.sort((a, b2) => Math.abs(a - mid) - Math.abs(b2 - mid));
    const top = along0 + d.headHeight;
    let count = 0;
    for (const z of zs) {
      for (const sgn of [1, -1]) {
        count += 1;
        if (count <= 12) {
          const seat = bank.axis
            .mul(top)
            .add(bank.side.mul(sgn * d.headWidth * 0.36))
            .add(v(0, 0, z));
          P.bolt(sb, seat, bank.axis, g.bore * 0.14, fastenerStyle);
        }
      }
    }
  }
  // Thermostat housing on the front of the (first) head.
  const bank1 = g.banks[0];
  const tPos = bank1.axis.mul(g.deck + d.headHeight * 0.55).add(v(0, 0, bank1.zMin - g.bore * 0.18));
  P.cyl(sb, tPos, Z, g.bore * 0.2, g.bore * 0.34, look, { name: "Thermostat" });
  P.anchor(sb, "Thermostat", CF.lookAt(tPos.sub(Z.mul(g.bore * 0.1)), tPos.sub(Z)));
  sb.explode = Y.mul(1.9);
}

export function buildCams(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  sb.approach = Y;
  sb.internal = true;
  if (g.isRotary) {
    // Porting: intake port tubes in the side plates sized by the port job.
    const id = ctx.part.id;
    const size = id.includes("peripheral") ? 0.9 : id.includes("bridge") ? 0.75 : id.includes("street") ? 0.6 : 0.5;
    for (const rotor of rotorList(g)) {
      const port = d.runnerPorts[rotor.index];
      P.cyl(sb, port.position.sub(X.mul(0.08)), X, 0.18, g.rotorRadius * 0.4 * size, L.machined, { name: "Port" });
      if (id.includes("bridge")) {
        P.cyl(sb, port.position.sub(X.mul(0.08)).add(Y.mul(g.rotorRadius * 0.25)), X, 0.18, g.rotorRadius * 0.22, L.machined, {
          name: "BridgePort",
        });
      }
    }
    sb.internal = false;
    return;
  }
  const look = finishOf(ctx, L.forged);
  const lift: number = ctx.part.mods?.lift ?? 1;
  const lobeH = g.bore * (0.13 + 0.06 * Math.min(Math.max(lift - 1, 0), 1));
  if (g.cams === "OHV") {
    // Single block-mounted cam in the V valley.
    const center = ohvCamCenter(g);
    const shaft = P.cyl(sb, center, Z, g.length * 0.95, g.bore * 0.26, look, { name: "Camshaft" });
    P.mover(sb, shaft, { kind: "spin", source: "crank", center, axis: Z, ratio: 0.5, phase: 0 });
    for (const c of cylinderList(g)) {
      // Lobes lift the tappet under the pushrod.
      const push = pushrodTop(g, d, c).sub(v(0, 0, c.z)).sub(center);
      for (const exhaust of [false, true]) {
        const zOff = c.z + (exhaust ? 1 : -1) * g.bore * 0.18;
        const dir = lobeDirection(c, exhaust, push);
        const p = center.add(dir.mul(g.bore * 0.1)).add(v(0, 0, zOff));
        const lobe = P.box(sb, v(g.bore * 0.22, lobeH + g.bore * 0.12, g.bore * 0.12), P.frame(p, dir, Z), look, {
          name: "Lobe",
          shadow: false,
        });
        P.mover(sb, lobe, {
          kind: "spin",
          source: "crank",
          center,
          axis: Z,
          ratio: 0.5,
          phase: 0,
          cyl: c.index,
          exhaust,
          pointAt: push.unit,
        });
      }
    }
    // Thrust plate at the front of the cam.
    const plate = center.add(v(0, 0, -g.length * 0.475));
    for (const sx of [-1, 1]) P.bolt(sb, plate.add(X.mul(sx * g.bore * 0.22)), Z.neg(), g.bore * 0.08, "Bolts");
    sb.explode = Y.mul(1.2).add(X.mul(1.0));
    return;
  }
  for (const bank of g.banks) {
    for (const axisInfo of camAxes(ctx, bank)) {
      const center = axisInfo.point.add(v(0, 0, (bank.zMin + bank.zMax) / 2));
      const length = bank.zMax - bank.zMin + g.bore * 0.2;
      const shaft = P.cyl(sb, center, Z, length, g.bore * 0.2, look, { name: "Camshaft" });
      const pivot = v(axisInfo.point.x, axisInfo.point.y, 0);
      P.mover(sb, shaft, { kind: "spin", source: "crank", center: pivot, axis: Z, ratio: 0.5, phase: 0 });
      for (const ci of bank.cylinders) {
        const c = g.cylinders[ci];
        const kinds = axisInfo.exhaust === undefined ? [false, true] : [axisInfo.exhaust];
        for (const exhaust of kinds) {
          // Overhead lobes press down the stem (DOHC) or the rocker pad (SOHC).
          const pointAt = axisInfo.exhaust === undefined ? c.axis.neg() : valveAxis(g, d, c.axis, c.side, exhaust)[0].neg();
          const dir = lobeDirection(c, exhaust, pointAt);
          for (const zOff of [-g.bore * 0.2, g.bore * 0.2]) {
            const p = v(pivot.x, pivot.y, c.z + zOff).add(dir.mul(g.bore * 0.07));
            const lobe = P.box(sb, v(g.bore * 0.2, lobeH + g.bore * 0.12, g.bore * 0.1), P.frame(p, dir, Z), look, {
              name: "Lobe",
              shadow: false,
            });
            P.mover(sb, lobe, {
              kind: "spin",
              source: "crank",
              center: pivot,
              axis: Z,
              ratio: 0.5,
              phase: 0,
              cyl: c.index,
              exhaust,
              pointAt,
            });
          }
        }
      }
      // Bearing caps: one more than cylinders (between bores and at both ends).
      const n = bank.cylinders.length;
      for (let k = 0; k <= n; k++) {
        const z = bank.zMin + (k * (bank.zMax - bank.zMin)) / n;
        const capCenter = v(pivot.x, pivot.y, z).add(bank.axis.mul(g.bore * 0.1));
        P.box(sb, v(g.bore * 0.34, g.bore * 0.1, g.bore * 0.12), P.frame(capCenter, bank.axis, Z), L.castAluminum, {
          name: "CamCap",
          shadow: false,
        });
        // The end caps carry the fasteners shown in the install.
        if (k === 0 || k === n) {
          const across = bank.axis.cross(Z).unit;
          for (const sgn of [-1, 1]) {
            const seat = capCenter.add(bank.axis.mul(g.bore * 0.05)).add(across.mul(sgn * g.bore * 0.12));
            P.bolt(sb, seat, bank.axis, g.bore * 0.06, "Bolts");
          }
        }
      }
    }
  }
  sb.explode = Y.mul(2.6);
}

function valveCounts(n: number): [number, number] {
  if (n >= 5) return [3, 2];
  if (n === 3) return [2, 1];
  if (n === 2) return [1, 1];
  return [2, 2];
}

export function buildValvetrain(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  sb.approach = Y;
  sb.internal = true;
  const id = ctx.part.id;
  if (g.isRotary) {
    // Apex seals ride in the rotor tips.
    const look: Look = id.includes("ceramic") ? L.machined : id.includes("race") ? L.steel : L.darkSteel;
    for (const rotor of rotorList(g)) {
      for (let k = 0; k <= 2; k++) {
        const a = (k * TAU) / 3;
        const p = v(Math.sin(a), Math.cos(a), 0).mul(g.rotorRadius * 0.97);
        const off = CF.at(p);
        const seal = P.box(sb, v(0.02, 0.03, g.rotorWidth), off, look, { name: "ApexSeal", shadow: false });
        P.mover(sb, seal, { kind: "rotor", rotor: rotor.index, offset: off });
      }
    }
    return;
  }
  const springLook: Look = id.includes("race") ? L.yellow : id.includes("uprated") || id.includes("dual") ? L.blue : L.steel;
  const retainerLook: Look = id.includes("ti") || id.includes("race") ? L.titanium : L.steel;
  const [nIn, nEx] = valveCounts(g.valvesPerCylinder);
  const b = g.bore;
  const liftScale: number = ctx.part.mods?.liftMult ?? 1;
  for (const c of cylinderList(g)) {
    for (const exhaust of [false, true]) {
      const count = exhaust ? nEx : nIn;
      const headD = b * (exhaust ? 0.3 : 0.35) * (count >= 3 ? 0.85 : 1);
      const [axisUp, seatOffset, stemLength] = valveAxis(g, d, c.axis, c.side, exhaust);
      for (let k = 1; k <= count; k++) {
        const zOff = count === 1 ? 0 : ((k - 1) / (count - 1) - 0.5) * b * 0.46;
        const seat = c.axis
          .mul(g.deck + 0.012)
          .add(c.side.mul(seatOffset))
          .add(v(0, 0, c.z + zOff));
        const liftAmount = headD * 0.26 * liftScale;
        const attach = (part: PartSpec): void =>
          P.mover(sb, part, { kind: "valve", cyl: c.index, exhaust, dir: axisUp.neg(), lift: liftAmount });
        attach(P.cyl(sb, seat.add(axisUp.mul(0.006)), axisUp, 0.012, headD, L.steel, { name: "ValveHead", shadow: false }));
        attach(P.cyl(sb, seat.add(axisUp.mul(stemLength / 2)), axisUp, stemLength, b * 0.06, L.steel, { name: "Stem", shadow: false }));
        attach(
          P.cyl(sb, seat.add(axisUp.mul(stemLength * 0.97)), axisUp, b * 0.04, b * 0.2, retainerLook, { name: "Retainer", shadow: false }),
        );
        // Springs stay in place (they compress against the head).
        P.cyl(sb, seat.add(axisUp.mul(stemLength * 0.78)), axisUp, stemLength * 0.32, b * 0.17, springLook, {
          name: "Spring",
          shadow: false,
        });
      }
    }
  }
  if (g.cams === "OHV") {
    // Pushrods and rockers above each bank.
    for (const c of cylinderList(g)) {
      const top = c.axis.mul(g.deck + d.headHeight).add(v(0, 0, c.z));
      const camPoint = ohvCamCenter(g).add(v(0, 0, c.z));
      P.pipe(sb, [camPoint, pushrodTop(g, d, c)], b * 0.05, L.steel, { name: "Pushrod", shadow: false });
      P.box(sb, v(b * 0.5, b * 0.08, b * 0.1), P.frame(top.add(c.axis.mul(b * 0.04)), c.axis, Z), L.forged, {
        name: "Rocker",
        shadow: false,
      });
    }
  }
  sb.explode = Y.mul(3.3);
}

function coverLook(ctx: Ctx): Look {
  const visual = ctx.engine.visual ?? {};
  const color = paintColor(visual.coverColor);
  const base = visual.coverStyle === "Crinkle" ? L.graphite : L.castAluminum;
  if (visual.coverColor === "Carbon") return L.carbon;
  return tinted(base, color);
}

export function buildTiming(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  sb.approach = Z.neg();
  const id = ctx.part.id;
  if (g.isRotary) {
    // Oil metering pump and its lines on the front cover.
    const pumpPos = v(-d.housingHalfX * 0.4, d.housingHalfY * 0.75, g.zFront - 0.12);
    const look = id.includes("electronic") ? L.billet : L.castAluminum;
    P.box(sb, v(0.22, 0.16, 0.18), CF.at(pumpPos), look, { name: "OilMeteringPump" });
    P.pipe(
      sb,
      [pumpPos.add(X.mul(0.11)), pumpPos.add(X.mul(0.4)), v(d.housingHalfX * 0.2, d.housingHalfY, g.zFront + 0.2)],
      0.025,
      L.braided,
      { name: "MeterLine", shadow: false },
    );
    P.splitBox(sb, v(d.housingHalfX * 2.1, d.housingHalfY * 2.0, 0.06), v(0, 0, g.zFront - 0.04), L.castAluminum, {
      name: "FrontCover",
      paint: "ValveCover",
    });
    for (const sx of [-1, 1]) {
      for (const sy of [-1, 1]) {
        P.bolt(sb, v(sx * d.housingHalfX * 0.85, sy * d.housingHalfY * 0.85, g.zFront - 0.07), Z.neg(), 0.05, "Bolts");
      }
    }
    sb.explode = Z.neg().mul(1.2);
    return;
  }
  const b = g.bore;
  let drive = ctx.engine.timingDrive;
  if (id === "timing_gear") drive = "Gear";
  else if (id === "timing_race_belt") drive = "Belt";
  const driveLook: Look = drive === "Belt" ? L.rubber : drive === "Gear" ? L.billet : L.darkSteel;
  const z = d.timingZ;
  const crankSprocketD = b * 0.5;
  const crankPos = v(0, 0, z);
  const sprocket = P.cyl(sb, crankPos, Z, 0.05, crankSprocketD, L.steel, { name: "CrankSprocket" });
  P.mover(sb, sprocket, { kind: "spin", source: "crank", center: V3.zero, axis: Z, ratio: 1 });
  const camPoints: V3[] = [];
  for (const bank of g.banks) for (const info of camAxes(ctx, bank)) camPoints.push(info.point);
  if (g.cams === "OHV") camPoints.push(ohvCamCenter(g));
  // Cam sprockets are twice the crank sprocket (half speed), shrunk where
  // neighbouring cams sit closer than that.
  let camSprocketD = crankSprocketD * 2;
  for (let i = 0; i < camPoints.length; i++) {
    for (let j = i + 1; j < camPoints.length; j++) {
      const gap = v(camPoints[i].x, camPoints[i].y, 0).sub(v(camPoints[j].x, camPoints[j].y, 0)).magnitude;
      camSprocketD = Math.min(camSprocketD, gap * 0.94);
    }
  }
  for (const p of camPoints) {
    const pos = v(p.x, p.y, z);
    const cam = P.cyl(sb, pos, Z, 0.05, camSprocketD, L.steel, { name: "CamSprocket" });
    P.mover(sb, cam, { kind: "spin", source: "crank", center: v(p.x, p.y, 0), axis: Z, ratio: 0.5 });
    // Spokes make the rotation visible.
    const spoke = P.box(sb, v(camSprocketD * 0.85, b * 0.06, 0.02), CF.at(pos.sub(Z.mul(0.03))), L.darkSteel, {
      name: "Spoke",
      shadow: false,
    });
    P.mover(sb, spoke, { kind: "spin", source: "crank", center: v(p.x, p.y, 0), axis: Z, ratio: 0.5 });
    if (drive === "Gear") {
      const mid = crankPos.add(pos).div(2);
      const idlerD = pos.sub(crankPos).magnitude * 0.55;
      const idler = P.cyl(sb, mid, Z, 0.05, idlerD, L.billet, { name: "Idler" });
      // Meshes with the crank gear, so it turns the other way.
      P.mover(sb, idler, { kind: "spin", source: "crank", center: v(mid.x, mid.y, 0), axis: Z, ratio: -crankSprocketD / idlerD });
    } else {
      // Belt / chain runs on both sides of the sprockets.
      const dir = pos.sub(crankPos).unit;
      const perp = v(-dir.y, dir.x, 0);
      for (const sgn of [-1, 1]) {
        const a = crankPos.add(perp.mul((sgn * crankSprocketD) / 2));
        const c2 = pos.add(perp.mul((sgn * camSprocketD) / 2));
        P.pipe(sb, [a, c2], b * 0.05, driveLook, { name: drive === "Belt" ? "Belt" : "Chain", shadow: false });
      }
    }
  }
  // Timing cover over the front, and valve covers on every head.
  const frontHeight = d.yTop - d.blockBottom;
  P.splitBox(
    sb,
    v(g.crankcaseWidth * 0.95, frontHeight * 0.92, 0.05),
    v(0, (d.yTop + d.blockBottom) / 2 - frontHeight * 0.03, d.coverZ),
    L.castAluminum,
    { name: "TimingCover", paint: "ValveCover" },
  );
  const style = ctx.engine.visual?.coverStyle ?? "Smooth";
  const look = coverLook(ctx);
  const accent = paintColor(ctx.engine.visual?.accent);
  for (const bank of g.banks) {
    const along0 = g.deck + 0.012 + d.headHeight;
    const [center, cf, length] = headBox(ctx, bank, along0, d.coverHeight);
    const size = v(d.headWidth * 0.9, d.coverHeight, length);
    let coverParts: PartSpec[];
    if (g.banks.length === 1 && bank.phi === 0) {
      coverParts = P.splitBox(sb, size, center, look, { name: "ValveCover", paint: "ValveCover" });
    } else {
      coverParts = [P.box(sb, size, cf, look, { name: "ValveCover", paint: "ValveCover", cut: center.x > 0 })];
    }
    if (style === "Ribbed" || style === "DieselCover") {
      for (let k = 1; k <= 5; k++) {
        const zRib = bank.zMin + (k * (bank.zMax - bank.zMin)) / 6;
        const p = bank.axis.mul(along0 + d.coverHeight + 0.008).add(v(0, 0, zRib));
        P.box(sb, v(d.headWidth * 0.7, 0.016, 0.03), P.frame(p, bank.axis, Z), look, {
          name: "Rib",
          paint: "ValveCover",
          cut: g.banks.length === 2 && p.x > 0,
          shadow: false,
        });
      }
    }
    // Oil filler cap and an accent strip.
    const capPos = bank.axis
      .mul(along0 + d.coverHeight + 0.02)
      .add(bank.side.mul(d.headWidth * 0.22))
      .add(v(0, 0, bank.zMin + (bank.zMax - bank.zMin) * 0.2));
    P.cyl(sb, capPos, bank.axis, 0.04, b * 0.32, tinted(L.plastic, accent), { name: "FillerCap", shadow: false });
    const label = ctx.engine.visual?.label;
    if (label && bank.index === g.banks.length) {
      const strip = P.box(
        sb,
        v(d.headWidth * 0.34, 0.004, Math.min(length * 0.55, 1.4)),
        P.frame(
          bank.axis
            .mul(along0 + d.coverHeight + 0.002)
            .sub(bank.side.mul(d.headWidth * 0.12))
            .add(v(0, 0, (bank.zMin + bank.zMax) / 2)),
          bank.axis,
          Z,
        ),
        tinted(L.plastic, accent),
        { name: "Badge", shadow: false },
      );
      P.label(strip, "Top", label, [240, 240, 240]);
    }
    for (const part of coverParts) part.cover = true;
    // Cover bolts (perimeter).
    for (const sgn of [-1, 1]) {
      for (const frac of [0.15, 0.5, 0.85]) {
        const seat = bank.axis
          .mul(along0 + d.coverHeight)
          .add(bank.side.mul(sgn * d.headWidth * 0.4))
          .add(v(0, 0, bank.zMin + (bank.zMax - bank.zMin) * frac));
        P.bolt(sb, seat, bank.axis, b * 0.1, "Bolts");
      }
    }
  }
  for (const sx of [-1, 1]) {
    for (const frac of [0.1, 0.5, 0.9]) {
      const y = d.blockBottom + (d.yTop - d.blockBottom) * frac;
      P.bolt(sb, v(sx * g.crankcaseWidth * 0.42, y, d.coverZ - 0.025), Z.neg(), b * 0.1, "Bolts");
    }
  }
  sb.explode = Z.neg().mul(1.0).add(Y.mul(1.8));
}

export function buildLubrication(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  sb.approach = Y.neg();
  const id = ctx.part.id;
  const width = g.isRotary ? d.housingHalfX * 2 : g.crankcaseWidth;
  const panLook = id === "oil_drysump" ? L.billet : L.castAluminum;
  const panCenter = v(0, d.blockBottom - d.panDepth / 2, 0);
  P.splitBox(sb, v(width * 0.96, d.panDepth, g.length * 0.94), panCenter, panLook, { name: "OilPan" });
  // Sump bowl at the rear.
  if (id !== "oil_drysump") {
    P.splitBox(sb, v(width * 0.7, d.panDepth * 0.5, g.length * 0.4), v(0, d.blockBottom - d.panDepth * 1.2, g.length * 0.22), panLook, {
      name: "Sump",
    });
    P.cyl(sb, v(0, d.blockBottom - d.panDepth * 1.45, g.length * 0.3), Y, 0.04, 0.08, L.steel, { name: "DrainPlug", shadow: false });
  }
  // Oil filter on the intake side.
  const filterPos = v(-width / 2 - 0.12, d.blockBottom + 0.12, g.length * 0.15);
  P.cyl(sb, filterPos, X.neg(), 0.22, 0.2, id === "oil_highvolume" ? L.blue : L.red, { name: "OilFilter" });
  if (id === "oil_cooler" || id === "oil_drysump") {
    // Oil cooler stacked in front of the radiator, with braided lines.
    const cooler = d.radiatorCenter.add(v(0, -d.radiatorSize.y * 0.62, -0.1));
    P.box(sb, v(d.radiatorSize.x * 0.55, 0.16, 0.06), CF.at(cooler), L.radiatorCore, { name: "OilCooler" });
    P.pipe(
      sb,
      [filterPos.sub(X.mul(0.1)), filterPos.sub(X.mul(0.1)).sub(Z.mul(0.2)), cooler.add(v(-0.3, 0, 0.05))],
      0.035,
      L.braided,
      { name: "OilLine", shadow: false },
    );
  }
  if (id === "oil_drysump") {
    // External stage pump and a tank.
    const pump = v(-width / 2 - 0.1, d.blockBottom - 0.05, -g.length * 0.2);
    P.cyl(sb, pump, Z, g.length * 0.4, 0.16, L.billet, { name: "ScavengePump" });
    const tank = v(d.xMin - 0.35, 0.2, g.zRear - 0.4);
    P.cyl(sb, tank, Y, 0.9, 0.3, L.billet, { name: "OilTank" });
    P.pipe(sb, [pump.sub(X.mul(0.08)), pump.sub(X.mul(0.25)), tank.sub(Y.mul(0.45))], 0.04, L.braided, {
      name: "OilLine",
      shadow: false,
    });
  }
  // Pan bolts.
  for (const sx of [-1, 1]) {
    for (const frac of [-0.4, 0, 0.4]) {
      P.bolt(sb, v(sx * width * 0.44, d.blockBottom - 0.015, g.length * frac), Y.neg(), g.bore * 0.09, "Bolts");
    }
  }
  sb.explode = Y.neg().mul(2.6);
}
