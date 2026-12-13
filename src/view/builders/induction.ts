// Intake, air filter, fuel, ignition, ECU, cooling and the accessory drive.

import { cylinderList, rotorList } from "../engineGeometry";
import { CF, V3 } from "../math3d";
import * as P from "../parts";
import type { Look, SlotBuild } from "../parts";
import { L, TAU, X, Y, Z, portCount, rad, v, type Ctx } from "./common";

export function buildIntake(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  const look = P.finishLook(ctx.part.visual?.finish, L.castAluminum);
  const inlineLike = g.architecture === "Inline" || g.isRotary;
  sb.approach = inlineLike ? X.neg() : Y;
  const runnerD = g.bore * (g.isRotary ? 0.36 : 0.42);
  const count = portCount(g);
  if (d.itb) {
    // Individual throttle bodies: short runner, butterfly housing, bell.
    for (let i = 1; i <= count; i++) {
      const port = d.runnerPorts[i];
      const out = port.lookVector;
      const tbPos = port.position.add(out.mul(g.bore * 0.55));
      P.pipe(sb, [port.position, tbPos], runnerD, look, { name: "Runner", paint: "Intake" });
      P.cyl(sb, tbPos.add(out.mul(0.05)), out, 0.12, runnerD * 1.25, L.machined, { name: "ThrottleBody" });
      const plate = P.cyl(sb, tbPos.add(out.mul(0.05)), Y, 0.004, runnerD * 0.95, L.steel, { name: "Butterfly", shadow: false });
      P.mover(sb, plate, { kind: "channel", channel: "throttle", center: tbPos.add(out.mul(0.05)), axis: Z, angle: rad(85) });
      P.anchor(sb, "ITB" + i, CF.lookAt(tbPos.add(out.mul(0.11)), tbPos.add(out)));
    }
    P.flangeBolts(sb, d.runnerPorts, runnerD * 0.72, g.bore * 0.09, "Bolts");
    // Linkage bar.
    const first = d.runnerPorts[1].position.add(d.runnerPorts[1].lookVector.mul(g.bore * 0.7));
    const last = d.runnerPorts[count].position.add(d.runnerPorts[count].lookVector.mul(g.bore * 0.7));
    P.pipe(sb, [first.add(Y.mul(0.08)), last.add(Y.mul(0.08))], 0.025, L.steel, { name: "Linkage", shadow: false });
    sb.explode = X.neg().mul(1.4).add(Y.mul(0.4));
    return;
  }
  // Plenum with runners to every port and a throttle body at the front.
  const plenum = P.box(sb, d.plenumSize, CF.at(d.plenumCenter), look, { name: "Plenum", paint: "Intake" });
  plenum.cut = d.plenumCenter.x > 0.05;
  for (let i = 1; i <= count; i++) {
    const port = d.runnerPorts[i];
    const out = port.lookVector;
    const mid = port.position.add(out.mul(g.bore * 0.35));
    const entry = v(d.plenumCenter.x, d.plenumCenter.y - d.plenumSize.y * 0.2, port.position.z);
    P.pipe(sb, [port.position, mid, entry], runnerD, look, { name: "Runner", paint: "Intake" });
  }
  P.flangeBolts(sb, d.runnerPorts, runnerD * 0.72, g.bore * 0.09, "Bolts");
  const throttle = d.throttle;
  // Throttle body (or charge inlet) flange.
  P.boltCircle(sb, throttle.position, throttle.lookVector, g.bore * 0.38, 4, 0.035, "Bolts", Math.PI / 4);
  if (!g.isDiesel) {
    P.cyl(sb, throttle.position.add(throttle.lookVector.mul(-0.08)), Z, 0.18, g.bore * 0.62, L.machined, { name: "ThrottleBody" });
    const center = throttle.position.sub(throttle.lookVector.mul(0.08));
    const plate = P.cyl(sb, center, Y, 0.004, g.bore * 0.55, L.steel, { name: "Butterfly", shadow: false });
    P.mover(sb, plate, { kind: "channel", channel: "throttle", center, axis: X, angle: rad(85) });
  } else {
    P.cyl(sb, throttle.position.sub(throttle.lookVector.mul(0.05)), Z, 0.12, g.bore * 0.6, look, { name: "ChargeInlet" });
  }
  P.anchor(sb, "Throttle", throttle);
  sb.explode = (inlineLike ? X.neg().mul(1.4) : Y.mul(1.2)).add(Y.mul(0.6));
}

function filterAt(sb: SlotBuild, mouth: CF, diameter: number, kind: string, scale: number): V3 {
  const out = mouth.lookVector;
  if (kind === "Box") {
    const center = mouth.position.add(out.mul(0.35 * scale));
    P.box(sb, v(0.5 * scale, 0.32 * scale, 0.55 * scale), P.frame(center, Y, out), L.plastic, { name: "Airbox" });
    P.box(sb, v(0.48 * scale, 0.03, 0.5 * scale), P.frame(center.add(Y.mul(0.17 * scale)), Y, out), L.greyPlastic, {
      name: "AirboxLid",
      shadow: false,
    });
    return center.add(out.mul(0.28 * scale));
  }
  if (kind === "Stack") {
    P.cyl(sb, mouth.position.add(out.mul(0.08)), out, 0.16, diameter * 1.1, L.polished, { name: "VelocityStack" });
    P.cyl(sb, mouth.position.add(out.mul(0.17)), out, 0.03, diameter * 1.6, L.polished, { name: "StackLip", shadow: false });
    return mouth.position.add(out.mul(0.18));
  }
  // Cone filter: stacked rings narrowing toward the end cap.
  const look = kind === "ConeBlack" ? L.filterBlack : L.filterRed;
  const length = 0.36 * scale;
  for (let k = 0; k <= 3; k++) {
    const t = k / 4;
    P.cyl(sb, mouth.position.add(out.mul(length * (t + 0.125))), out, length / 4, diameter * (1.5 - 0.35 * t), look, {
      name: "Filter",
      shadow: false,
    });
  }
  P.cyl(sb, mouth.position.add(out.mul(length + 0.01)), out, 0.02, diameter * 1.15, L.machined, { name: "FilterCap" });
  return mouth.position.add(out.mul(length));
}

export function buildAirIntake(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  sb.approach = Z.neg();
  const id = ctx.part.id;
  const kind = id === "air_stacks" ? "Stack" : id === "air_cone" ? "Cone" : id === "air_cai" ? "ConeBlack" : "Box";
  const tubeLook: Look = id === "air_stock" ? L.plastic : L.polished;
  const mouths: V3[] = [];
  if (d.itb) {
    const count = portCount(g);
    for (let i = 1; i <= count; i++) {
      const port = d.runnerPorts[i];
      const out = port.lookVector;
      const tb = port.position.add(out.mul(g.bore * 0.55 + 0.11));
      const mouth = CF.lookAt(tb, tb.add(out));
      mouths.push(filterAt(sb, mouth, g.bore * 0.42, kind === "Box" ? "Cone" : kind, 0.5));
      if (i === 1 || i === count) P.clamp(sb, tb.add(out.mul(0.02)), out, g.bore * 0.46);
    }
  } else if (d.turbos.length > 0) {
    for (const t of d.turbos) {
      if (t.role !== "HP") {
        const inlet = t.compIn;
        const tubeEnd = inlet.position.add(inlet.lookVector.mul(0.25));
        P.pipe(sb, [inlet.position, tubeEnd], t.size * 0.55, L.rubber, { name: "Coupler" });
        P.clamp(sb, inlet.position.add(inlet.lookVector.mul(0.05)), inlet.lookVector, t.size * 0.55);
        mouths.push(filterAt(sb, CF.lookAt(tubeEnd, tubeEnd.add(inlet.lookVector)), t.size * 0.5, kind === "Stack" ? "Cone" : kind, 1));
      }
    }
  } else {
    const throttle = d.throttle;
    const start = throttle.position;
    const points = [start, start.add(throttle.lookVector.mul(0.25))];
    const diameter = g.bore * 0.62;
    P.clamp(sb, start.add(throttle.lookVector.mul(0.05)), throttle.lookVector, diameter);
    if (kind === "ConeBlack") {
      // Cold-air intake drops low and forward, away from engine heat.
      const low = v(start.x - 0.2, d.blockBottom, d.pulleyZ - 0.6);
      points.push(v(start.x - 0.2, start.y, low.z + 0.3));
      points.push(low.add(Z.mul(0.3)));
      points.push(low);
      P.pipe(sb, points, diameter, tubeLook, { name: "IntakeTube" });
      mouths.push(filterAt(sb, CF.lookAt(low, low.sub(Z)), diameter, kind, 1));
    } else if (kind === "Box") {
      const boxMouth = start.add(throttle.lookVector.mul(0.5));
      points.push(boxMouth);
      P.pipe(sb, points, diameter, id === "air_panel" ? L.polished : L.rubber, { name: "IntakeTube" });
      mouths.push(filterAt(sb, CF.lookAt(boxMouth, boxMouth.add(throttle.lookVector)), diameter, "Box", 1));
      if (id === "air_panel") {
        P.box(sb, v(0.4, 0.02, 0.4), CF.at(boxMouth.add(throttle.lookVector.mul(0.35)).add(Y.mul(0.17))), L.filterRed, {
          name: "PanelFilter",
          shadow: false,
        });
      }
    } else {
      const tip = start.add(throttle.lookVector.mul(0.12));
      P.pipe(sb, [start, tip], diameter, L.rubber, { name: "Coupler" });
      mouths.push(filterAt(sb, CF.lookAt(tip, tip.add(throttle.lookVector)), diameter, kind, 1));
    }
  }
  mouths.forEach((p, i) => P.anchor(sb, "IntakeMouth" + (i + 1), CF.at(p)));
  if (mouths[0]) P.anchor(sb, "Intake", CF.at(mouths[0]));
  sb.explode = X.neg().mul(1.6).sub(Z.mul(1.0));
}

export function buildFuel(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  const id = ctx.part.id;
  sb.approach = g.architecture === "Inline" ? X.neg() : Y;
  const stock = id === "fuel_stock" || id === "dfuel_stock";
  const railLook = stock ? L.steel : L.red;
  const lineLook = stock ? L.rubber : L.braided;
  if (g.isDiesel) {
    // Common rail with a high-pressure pump and a line to every injector.
    for (const bank of g.banks) {
      const top = g.deck + d.headHeight + d.coverHeight;
      const railPos = bank.axis.mul(top + 0.1).sub(bank.side.mul(d.headWidth * 0.32));
      const railCenter = railPos.add(v(0, 0, (bank.zMin + bank.zMax) / 2));
      P.cyl(sb, railCenter, Z, bank.zMax - bank.zMin, g.bore * 0.18, railLook, { name: "CommonRail" });
      for (const ci of bank.cylinders) {
        const c = g.cylinders[ci];
        const inj = c.axis.mul(top + 0.04).add(v(0, 0, c.z));
        P.cyl(sb, inj, c.axis, 0.2, g.bore * 0.12, L.machined, { name: "Injector" });
        P.pipe(sb, [v(railPos.x, railPos.y, c.z), inj.add(c.axis.mul(0.1))], 0.02, L.steel, { name: "InjectorLine", shadow: false });
      }
    }
    const pump = v(d.xMin - 0.1, g.deck * 0.3, g.zFront + 0.3);
    P.cyl(sb, pump, Z, 0.32, 0.22, L.castAluminum, { name: "HighPressurePump" });
    P.boltCircle(sb, pump.sub(Z.mul(0.17)), Z.neg(), 0.08, 3, 0.03, "Bolts");
    for (const bank of g.banks) {
      const top = g.deck + d.headHeight + d.coverHeight;
      const railPos = bank.axis.mul(top + 0.1).sub(bank.side.mul(d.headWidth * 0.32));
      for (const t of [0.2, 0.8]) {
        const z = bank.zMin + (bank.zMax - bank.zMin) * t;
        P.bolt(sb, railPos.add(bank.axis.mul(g.bore * 0.09)).add(v(0, 0, z)), bank.axis, 0.03, "Bolts");
      }
    }
    sb.explode = Y.mul(1.3).sub(X.mul(0.8));
    return;
  }
  const count = portCount(g);
  const cc = ctx.part.mods.injectorCc;
  const injScale = typeof cc === "number" ? Math.min(Math.max(cc / 600, 0.8), 1.6) : 1;
  const injPositions: V3[] = [];
  for (let i = 1; i <= count; i++) {
    const port = d.runnerPorts[i];
    const out = port.lookVector;
    const p = port.position.add(out.mul(g.bore * 0.3)).add(Y.mul(g.bore * 0.22));
    injPositions[i] = p;
    P.cyl(sb, p, Y.add(out.mul(0.3)), g.bore * 0.32 * injScale, g.bore * 0.1 * injScale, id === "fuel_stock" ? L.plastic : L.blue, {
      name: "Injector",
      shadow: false,
    });
  }
  const first = injPositions[1];
  const last = injPositions[count];
  const railY = first.y + g.bore * 0.18;
  const railA = v(first.x, railY, Math.min(first.z, last.z) - 0.08);
  const railB = v(first.x, railY, Math.max(first.z, last.z) + 0.08);
  P.pipe(sb, [railA, railB], g.bore * 0.14, railLook, { name: "FuelRail" });
  for (const t of [0.2, 0.8]) P.bolt(sb, railA.lerp(railB, t).add(Y.mul(g.bore * 0.07)), Y, 0.03, "Bolts");
  if (g.architecture !== "Inline" && !g.isRotary && count > 1) {
    // Second bank rail for V/boxer engines.
    const other = injPositions[g.banks[1].cylinders[0]];
    if (other) {
      const a2 = v(other.x, railY, railA.z);
      const b2 = v(other.x, railY, railB.z);
      P.pipe(sb, [a2, b2], g.bore * 0.14, railLook, { name: "FuelRail" });
      for (const t of [0.2, 0.8]) P.bolt(sb, a2.lerp(b2, t).add(Y.mul(g.bore * 0.07)), Y, 0.03, "Bolts");
    }
  }
  const regulator = railB.add(Z.mul(0.1));
  P.cyl(sb, regulator, Z, 0.1, g.bore * 0.26, L.machined, { name: "Regulator" });
  P.pipe(
    sb,
    [regulator.add(Z.mul(0.05)), regulator.add(Z.mul(0.3)), v(regulator.x, d.blockBottom, regulator.z + 0.3)],
    0.03,
    lineLook,
    { name: "FuelLine", shadow: false },
  );
  sb.explode = (g.architecture === "Inline" ? X.neg().mul(1.0) : V3.zero).add(Y.mul(1.1));
}

export function buildIgnition(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  const id = ctx.part.id;
  sb.approach = Y;
  if (g.isDiesel) {
    // Glow plugs on the intake side with a bus bar (grid heater adds an intake heater).
    for (const c of cylinderList(g)) {
      const p = c.axis
        .mul(g.deck + d.headHeight * 0.4)
        .sub(c.side.mul(d.headWidth / 2 + 0.03))
        .add(v(0, 0, c.z + g.bore * 0.25));
      const plug = P.cyl(sb, p, c.side.neg(), 0.08, 0.05, L.machined, { name: "GlowPlug", shadow: false });
      P.fastener(sb, [plug], c.side.neg(), 0.08);
    }
    const bank = g.banks[0];
    const busY = bank.axis.mul(g.deck + d.headHeight * 0.4).sub(bank.side.mul(d.headWidth / 2 + 0.08));
    P.pipe(sb, [busY.add(v(0, 0, bank.zMin)), busY.add(v(0, 0, bank.zMax))], 0.02, L.copper, { name: "BusBar", shadow: false });
    if (id === "glow_grid") {
      P.box(sb, v(0.3, 0.1, 0.24), CF.at(d.throttle.position.add(d.throttle.lookVector.mul(0.15))), L.machined, {
        name: "GridHeater",
      });
    }
    sb.explode = Y.mul(1.0).sub(X.mul(1.2));
    return;
  }
  const coilLook: Look = id === "ign_race" ? L.yellow : id === "ign_cold" ? L.blue : id === "ign_perf" ? L.red : L.plastic;
  if (g.isRotary) {
    for (const rotor of rotorList(g)) {
      for (const dy of [-0.18, 0.18]) {
        const p = v(d.housingHalfX + 0.06, dy * d.housingHalfY * 2, rotor.z);
        const plug = P.cyl(sb, p, X, 0.14, 0.07, L.machined, { name: "SparkPlug", shadow: false, cut: true });
        P.fastener(sb, [plug], X, 0.1);
        P.box(sb, v(0.12, 0.1, 0.1), CF.at(p.add(X.mul(0.12))), coilLook, { name: "Coil", cut: true });
      }
    }
    sb.explode = X.mul(1.2);
    return;
  }
  const top = g.deck + d.headHeight + d.coverHeight;
  for (const c of cylinderList(g)) {
    const base = c.axis.mul(top).add(v(0, 0, c.z));
    P.cyl(sb, base.add(c.axis.mul(0.07)), c.axis, 0.18, g.bore * 0.22, coilLook, {
      name: "Coil",
      cut: g.banks.length === 2 && base.x > 0,
    });
    P.box(sb, v(g.bore * 0.2, g.bore * 0.12, g.bore * 0.3), P.frame(base.add(c.axis.mul(0.17)), c.axis, Z), L.plastic, {
      name: "Connector",
      shadow: false,
    });
    // Hold-down bolt on the coil's tab.
    P.bolt(sb, base.add(v(0, 0, g.bore * 0.24)), c.axis, 0.03, "Bolts");
  }
  sb.explode = Y.mul(3.4);
}

export function buildEcu(sb: SlotBuild, ctx: Ctx): void {
  const d = ctx.plan;
  const id = ctx.part.id;
  sb.approach = X.neg();
  const center = d.ecuCenter;
  const bodyLook: Look = id === "ecu_race" ? L.carbon : id === "ecu_standalone" ? L.red : L.castAluminum;
  const size = id === "ecu_race" ? v(0.12, 0.5, 0.62) : v(0.1, 0.42, 0.52);
  P.box(sb, size, CF.at(center), bodyLook, { name: "EcuCase" });
  P.box(sb, v(0.04, size.y * 0.6, 0.08), CF.at(center.add(X.mul(0.06)).add(Z.mul(size.z / 2 - 0.08))), L.plastic, {
    name: "Connector",
    shadow: false,
  });
  if (id === "ecu_piggyback") {
    P.box(sb, v(0.08, 0.22, 0.26), CF.at(center.sub(Y.mul(0.35))), L.blue, { name: "Piggyback" });
  } else if (id === "ecu_race") {
    const screen = P.box(sb, v(0.01, 0.2, 0.3), CF.at(center.sub(X.mul(0.065))), L.plastic, { name: "Display" });
    screen.look = { color: [40, 180, 255], material: "Neon" };
  }
  // Bracket to the block and the harness running forward.
  const bracket = center.add(X.mul(0.18)).sub(Y.mul(size.y / 2));
  P.box(sb, v(0.3, 0.04, 0.3), CF.at(bracket), L.darkSteel, { name: "Bracket" });
  for (const [cx, cz] of [
    [-1, -1],
    [1, 1],
    [1, -1],
    [-1, 1],
  ]) {
    P.bolt(sb, bracket.add(v(cx * 0.1, 0.02, cz * 0.1)), Y, 0.03, "Bolts");
  }
  const harnessStart = center.add(X.mul(0.06)).add(Z.mul(size.z / 2 - 0.08));
  const g = ctx.g;
  P.pipe(
    sb,
    [harnessStart, harnessStart.add(X.mul(0.2)), v(d.xMin * 0.5, d.yTop - 0.05, g.zRear - 0.2), v(d.xMin * 0.5, d.yTop - 0.05, g.zFront + 0.2)],
    0.05,
    L.plastic,
    { name: "Harness", shadow: false },
  );
  sb.explode = X.neg().mul(2.2);
}

export function buildCooling(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  sb.approach = Z.neg();
  const id = ctx.part.id;
  const fanCap: number = ctx.part.mods.fan ?? 1;
  const rc = d.radiatorCenter;
  const rs = d.radiatorSize;
  const tankLook = id === "cool_race" || id === "cool_3row" ? L.billet : L.plastic;
  P.box(sb, rs, CF.at(rc), L.radiatorCore, { name: "RadiatorCore" });
  for (const sx of [-1, 1]) {
    P.box(sb, v(0.1, rs.y * 1.04, rs.z * 1.2), CF.at(rc.add(X.mul(sx * (rs.x / 2 + 0.05)))), tankLook, { name: "EndTank" });
  }
  // Upper mounting brackets on the end tanks.
  for (const sx of [-1, 1]) P.bolt(sb, rc.add(X.mul(sx * (rs.x / 2 + 0.05))).add(Y.mul(rs.y * 0.52)), Y, 0.04, "Bolts");
  // Shroud and fan(s) between the radiator and the engine.
  const fanD = Math.min(rs.x, rs.y) * 0.82;
  const fanZ = rc.z + rs.z / 2 + 0.12;
  P.box(sb, v(rs.x * 0.96, rs.y * 0.96, 0.04), CF.at(rc.x, rc.y, fanZ - 0.06), L.plastic, { name: "Shroud", transparency: 0.2 });
  const fanCount = fanCap >= 1.4 ? 2 : 1;
  for (let k = 1; k <= fanCount; k++) {
    const fx = fanCount === 1 ? 0 : (k - 1.5) * rs.x * 0.48;
    const hub = v(fx, rc.y, fanZ);
    const blades = fanCount === 2 ? fanD * 0.55 : fanD;
    P.cyl(sb, hub, Z, 0.06, 0.1, L.plastic, { name: "FanMotor" });
    for (let blade = 0; blade <= 4; blade++) {
      const a = (blade * TAU) / 5;
      const dir = v(Math.sin(a), Math.cos(a), 0);
      const p = hub.add(dir.mul(blades * 0.25));
      const part = P.box(sb, v(blades * 0.14, blades * 0.46, 0.012), P.frame(p, dir, Z).mul(CF.angles(0, rad(25), 0)), L.plastic, {
        name: "FanBlade",
        shadow: false,
      });
      P.mover(sb, part, { kind: "spin", source: "fan", center: v(fx, rc.y, 0), axis: Z, ratio: 1 });
    }
  }
  P.anchor(sb, "Fan", CF.at(rc.x, rc.y, fanZ));
  // Radiator support legs to the floor.
  for (const sx of [-1, 1]) {
    const top = rc.add(X.mul(sx * rs.x * 0.4)).sub(Y.mul(rs.y / 2));
    P.box(sb, v(0.08, top.y - d.floorY, 0.08), CF.at(top.x, (top.y + d.floorY) / 2, top.z), L.darkSteel, { name: "Support" });
  }
  // Hoses: radiator top tank -> thermostat, bottom tank -> water pump.
  const hoseLook = id === "cool_race" ? L.blue : L.rubber;
  const bank1 = g.banks[0];
  const thermo = g.isRotary
    ? v(0, d.housingHalfY * 0.7, g.zFront - 0.1)
    : bank1.axis.mul(g.deck + d.headHeight * 0.55).add(v(0, 0, bank1.zMin - g.bore * 0.3));
  const topTank = rc.add(X.mul(rs.x / 2 + 0.05)).add(Y.mul(rs.y * 0.35));
  P.pipe(sb, [topTank, topTank.add(Z.mul(0.25)), v(thermo.x, thermo.y, topTank.z + 0.25), thermo], 0.12, hoseLook, {
    name: "UpperHose",
  });
  const pumpPos = v(g.crankcaseWidth * 0.18, g.isRotary ? 0 : g.crankRadius + g.bore * 0.35, d.pulleyZ + 0.05);
  const bottomTank = rc.sub(X.mul(rs.x / 2 + 0.05)).sub(Y.mul(rs.y * 0.35));
  P.pipe(
    sb,
    [bottomTank, bottomTank.add(Z.mul(0.3)), v(pumpPos.x, bottomTank.y, bottomTank.z + 0.3), pumpPos],
    0.12,
    hoseLook,
    { name: "LowerHose" },
  );
  // Accessory drive: crank pulley, water pump pulley, alternator and the belt.
  const crankPulleyD = g.bore * (g.isRotary ? 0.9 : 1.1);
  const crankPulley = P.cyl(sb, v(0, 0, d.pulleyZ), Z, 0.08, crankPulleyD, L.castIron, { name: "CrankPulley" });
  P.mover(sb, crankPulley, { kind: "spin", source: "crank", center: V3.zero, axis: Z, ratio: 1 });
  const mark = P.box(sb, v(0.02, crankPulleyD * 0.4, 0.01), CF.at(0, crankPulleyD * 0.25, d.pulleyZ - 0.045), L.yellow, {
    name: "TimingMark",
    shadow: false,
  });
  P.mover(sb, mark, { kind: "spin", source: "crank", center: V3.zero, axis: Z, ratio: 1 });
  const wpD = crankPulleyD * 0.7;
  const wp = P.cyl(sb, v(pumpPos.x, pumpPos.y, d.pulleyZ), Z, 0.07, wpD, L.steel, { name: "WaterPumpPulley" });
  P.mover(sb, wp, { kind: "spin", source: "crank", center: v(pumpPos.x, pumpPos.y, 0), axis: Z, ratio: crankPulleyD / wpD });
  const altPos = v(-g.crankcaseWidth * 0.42, g.isRotary ? d.housingHalfY * 0.4 : g.deck * 0.55, d.pulleyZ);
  const altD = crankPulleyD * 0.45;
  P.cyl(sb, altPos.add(Z.mul(0.25)), Z, 0.42, 0.34, L.castAluminum, { name: "Alternator" });
  const alt = P.cyl(sb, altPos, Z, 0.07, altD, L.steel, { name: "AlternatorPulley" });
  // Pivot and adjuster bolts through the alternator's ears.
  P.bolt(sb, altPos.add(Z.mul(0.04)).sub(Y.mul(0.19)), Z.neg(), 0.035, "Bolts");
  P.bolt(sb, altPos.add(Z.mul(0.04)).add(X.mul(0.19)), Z.neg(), 0.035, "Bolts");
  P.mover(sb, alt, { kind: "spin", source: "crank", center: v(altPos.x, altPos.y, 0), axis: Z, ratio: crankPulleyD / altD });
  const crankP = v(0, 0, d.pulleyZ);
  const wpP = v(pumpPos.x, pumpPos.y, d.pulleyZ);
  P.pipe(sb, [crankP.add(Y.mul(crankPulleyD / 2)), wpP.add(Y.mul(wpD / 2))], 0.03, L.rubber, { name: "Belt", shadow: false });
  P.pipe(sb, [wpP.add(X.mul(wpD / 2)), altPos.add(X.mul(altD / 2)).add(Y.mul(0.02))], 0.03, L.rubber, { name: "Belt", shadow: false });
  P.pipe(sb, [altPos.sub(Y.mul(altD / 2)), crankP.sub(X.mul(crankPulleyD / 2))], 0.03, L.rubber, { name: "Belt", shadow: false });
  sb.explode = Z.neg().mul(1.6);
}
