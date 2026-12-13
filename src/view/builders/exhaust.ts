// Exhaust and forced induction: manifold, turbos, intercooler and charge
// piping, wastegate, blow-off valve, exhaust piping and the muffler.

import { CF, V3 } from "../math3d";
import * as P from "../parts";
import type { Look, SlotBuild } from "../parts";
import { L, TAU, X, Y, Z, exhaustSources, portCount, rad, route, v, type Ctx } from "./common";

export function buildExhaustManifold(sb: SlotBuild, ctx: Ctx): void {
  const g = ctx.g;
  const d = ctx.plan;
  sb.approach = X;
  const id = ctx.part.id;
  const tubular = id.includes("tubular") || id.includes("longtube");
  const look = tubular ? L.steel : L.castIron;
  const runnerD = g.bore * (tubular ? 0.36 : 0.42);
  const count = portCount(g);
  // Each port routes to the nearest collector (bank-local for V twins).
  const collectorFor = (i: number): CF => {
    if (d.collectors.length === 1) return d.collectors[0];
    const port = d.exhaustPorts[i].position;
    let best = d.collectors[0];
    let bestDist = Infinity;
    for (const cf of d.collectors) {
      const dist = cf.position.sub(port).magnitude;
      if (dist < bestDist) {
        best = cf;
        bestDist = dist;
      }
    }
    return best;
  };
  const length = id.includes("longtube") ? 0.55 : tubular ? 0.35 : 0.18;
  for (let i = 1; i <= count; i++) {
    const port = d.exhaustPorts[i];
    const out = port.lookVector;
    const col = collectorFor(i);
    const p1 = port.position.add(out.mul(g.bore * 0.25));
    const p2 = p1.add(out.mul(length * 0.5)).sub(Y.mul(length));
    const target = col.position.sub(col.lookVector.mul(0.06));
    const points = tubular ? [port.position, p1, p2, target] : [port.position, p1, target];
    P.pipe(sb, points, runnerD, look, { name: "Primary", glow: true });
  }
  for (const col of d.collectors) {
    P.cyl(sb, col.position, col.lookVector, 0.1, runnerD * 1.5, look, { name: "Collector", glow: true });
  }
  P.flangeBolts(sb, d.exhaustPorts, runnerD * 0.72, g.bore * 0.09, "Studs");
  if (d.turbos.length >= 2 && d.turbos[1].role === "HP") {
    // Inter-stage pipe: HP turbine outlet into the LP turbine inlet.
    const hp = d.turbos[1];
    const lp = d.turbos[0];
    P.pipe(
      sb,
      [hp.turbineOut.position, hp.turbineOut.position.add(hp.turbineOut.lookVector.mul(0.2)), lp.turbineIn.position],
      hp.size * 0.45,
      L.castIron,
      { name: "InterstagePipe", glow: true },
    );
  }
  // Heat shield over cast manifolds.
  if (!tubular && !g.isRotary) {
    for (const bank of g.banks) {
      const p = bank.axis
        .mul(g.deck + d.headHeight * 0.4)
        .add(bank.side.mul(d.headWidth / 2 + g.bore * 0.32))
        .add(v(0, 0, (bank.zMin + bank.zMax) / 2));
      P.box(sb, v(0.02, d.headHeight * 0.8, bank.zMax - bank.zMin), P.frame(p, bank.axis, Z), L.heatShield, {
        name: "HeatShield",
        cut: p.x > 0.05,
      });
    }
  }
  d.collectors.forEach((col, i) => P.anchor(sb, "Collector" + (i + 1), col));
  sb.explode = X.mul(1.3);
}

function wheel(sb: SlotBuild, center: V3, axis: V3, diameter: number, look: Look, unit: number, name: string): void {
  const source = "turbo" + unit;
  const hub = P.cyl(sb, center, axis, diameter * 0.25, diameter * 0.3, look, { name: name + "Hub", shadow: false });
  P.mover(sb, hub, { kind: "spin", source, center, axis, ratio: 1 });
  const perp = P.axisCFrame(center, axis);
  for (let blade = 0; blade <= 5; blade++) {
    const a = (blade * TAU) / 6;
    const dir = perp.upVector.mul(Math.cos(a)).add(perp.lookVector.mul(Math.sin(a))).unit;
    const bladeCf = P.frame(center.add(dir.mul(diameter * 0.25)), dir, axis).mul(CF.angles(0, rad(30), 0));
    const part = P.box(sb, v(0.01, diameter * 0.42, diameter * 0.22), bladeCf, look, { name: name + "Blade", shadow: false });
    P.mover(sb, part, { kind: "spin", source, center, axis, ratio: 1 });
  }
}

export function buildTurbo(sb: SlotBuild, ctx: Ctx): void {
  const d = ctx.plan;
  sb.approach = X;
  const id = ctx.part.id;
  const compressorLook = id.includes("bb") ? L.billet : L.castAluminum;
  for (const t of d.turbos) {
    const s = t.size;
    // Turbine housing (cast iron, glows), centre housing, compressor housing.
    P.cyl(sb, t.turbine, t.axis, s * 0.42, s * 0.92, L.castIron, { name: "TurbineHousing", glow: true });
    P.ball(sb, t.turbine.add(t.turbineIn.lookVector.mul(s * 0.25)), s * 0.5, L.castIron, { name: "Volute", glow: true });
    P.cyl(sb, t.center, t.axis, s * 0.36, s * 0.48, L.steel, { name: "CenterHousing" });
    P.cyl(sb, t.compressor, t.axis, s * 0.4, s * 1.02, compressorLook, { name: "CompressorHousing", paint: "Turbo" });
    P.cyl(sb, t.compIn.position.sub(t.compIn.lookVector.mul(s * 0.08)), t.axis, s * 0.18, s * 0.6, compressorLook, {
      name: "Inducer",
      paint: "Turbo",
    });
    P.pipe(sb, [t.compressor, t.compOut.position], s * 0.36, compressorLook, { name: "CompressorOutlet", paint: "Turbo" });
    P.pipe(sb, [t.turbine, t.turbineOut.position], s * 0.42, L.castIron, { name: "TurbineOutlet", glow: true });
    P.cyl(sb, t.turbineIn.position, t.turbineIn.lookVector, 0.04, s * 0.6, L.castIron, { name: "TurbineFlange", glow: true });
    // Turbine inlet studs into the manifold flange.
    P.boltCircle(sb, t.turbineIn.position, t.turbineIn.lookVector.neg(), s * 0.34, 4, 0.04, "Studs", Math.PI / 4);
    // Spinning wheels at the inlet and outlet faces.
    wheel(sb, t.compIn.position.sub(t.compIn.lookVector.mul(s * 0.15)), t.axis, s * 0.5, L.billet, t.index, "Compressor");
    wheel(sb, t.turbineOut.position.add(t.axis.mul(s * 0.12)), t.axis, s * 0.45, L.forged, t.index, "Turbine");
    // Oil and coolant feed lines.
    P.pipe(sb, [t.center.add(Y.mul(s * 0.24)), t.center.add(Y.mul(s * 0.6)).sub(X.mul(0.2))], 0.025, L.braided, {
      name: "OilFeed",
      shadow: false,
    });
    if (d.diesel) {
      // Variable vane actuator.
      P.box(sb, v(0.12, 0.12, 0.16), CF.at(t.turbine.sub(Y.mul(s * 0.55))), L.plastic, { name: "VaneActuator" });
    }
    P.anchor(sb, "Turbo" + t.index, CF.lookAt(t.compressor, t.compressor.add(t.axis)));
    P.anchor(sb, "CompIn" + t.index, t.compIn);
    P.anchor(sb, "TurbineOut" + t.index, t.turbineOut);
  }
  if (d.turbos.length >= 2 && d.turbos[1].role === "HP") {
    const lp = d.turbos[0];
    const hp = d.turbos[1];
    // LP compressor feeds the HP compressor.
    P.pipe(
      sb,
      [lp.compOut.position, lp.compOut.position.add(Y.mul(0.1)), hp.compIn.position.add(hp.compIn.lookVector.mul(0.25)), hp.compIn.position],
      lp.size * 0.35,
      L.polished,
      { name: "InterstageCharge" },
    );
  }
  sb.explode = X.mul(2.3).add(Y.mul(0.4));
}

export function buildIntercooler(sb: SlotBuild, ctx: Ctx): void {
  const d = ctx.plan;
  sb.approach = Z.neg();
  const kind = d.intercoolerKind;
  if (!kind || d.turbos.length === 0) return;
  const c = d.intercoolerCenter;
  const s = d.intercoolerSize;
  const pipeD = d.b * 0.55;
  const pipeLook = L.polished;
  if (kind === "Front" || kind === "TopMount") {
    P.box(sb, s, CF.at(c), L.radiatorCore, { name: "IntercoolerCore" });
    for (const sx of [-1, 1]) {
      const tankSize = kind === "Front" ? v(0.12, s.y * 1.05, s.z * 1.3) : v(0.12, s.y * 1.3, s.z * 1.02);
      const tank = c.add(X.mul(sx * (s.x / 2 + 0.06)));
      P.box(sb, tankSize, CF.at(tank), L.castAluminum, { name: "EndTank" });
      // Mounting bolts through the end tank brackets.
      if (kind === "Front") P.bolt(sb, tank.add(Y.mul(tankSize.y / 2 + 0.01)), Y, 0.035, "Bolts");
      else P.bolt(sb, tank.add(Y.mul(tankSize.y / 2)), Y, 0.035, "Bolts");
    }
  } else if (kind === "AirToWater") {
    P.box(sb, s, CF.at(c), L.castAluminum, { name: "ChargeCooler" });
    for (const [cx, cz] of [
      [-1, -1],
      [1, 1],
      [1, -1],
      [-1, 1],
    ]) {
      P.bolt(sb, c.add(v(cx * s.x * 0.42, s.y / 2, cz * s.z * 0.42)), Y, 0.03, "Bolts");
    }
    P.pipe(sb, [c.add(Y.mul(s.y / 2)), c.add(Y.mul(s.y / 2 + 0.2)).sub(X.mul(0.3))], 0.05, L.rubber, {
      name: "CoolantLine",
      shadow: false,
    });
  }
  // Hot side: compressor outlet(s) to the intercooler inlet (a compound LP stage feeds the HP compressor instead).
  for (const t of d.turbos) {
    if (t.role !== "LP") P.pipe(sb, route(t.compOut, d.icIn, 0.2), pipeD, pipeLook, { name: "HotPipe" });
  }
  // Cold side: intercooler outlet to the throttle / charge inlet.
  const coldRoute = route(d.icOut, d.throttle, 0.25);
  P.pipe(sb, coldRoute, pipeD, pipeLook, { name: "ColdPipe" });
  // Silicone couplers at the ends, clamped.
  P.clamp(sb, d.throttle.position.add(d.throttle.lookVector.mul(0.1)), d.throttle.lookVector, pipeD * 1.15);
  P.cyl(sb, d.throttle.position.add(d.throttle.lookVector.mul(0.06)), d.throttle.lookVector, 0.1, pipeD * 1.15, L.blue, {
    name: "Coupler",
    shadow: false,
  });
  // Where the blow-off valve mounts.
  const a = coldRoute[coldRoute.length - 3];
  const b2 = coldRoute[coldRoute.length - 2];
  const bovPoint = a.lerp(b2, 0.5);
  P.anchor(sb, "BovMount", CF.lookAt(bovPoint, bovPoint.add(Y)));
  sb.explode = Z.neg().mul(2.2).sub(Y.mul(0.4));
}

export function buildWastegate(sb: SlotBuild, ctx: Ctx): void {
  const d = ctx.plan;
  sb.approach = X;
  const mods = ctx.part.mods;
  if (d.turbos.length === 0) return;
  const t = d.turbos[0];
  const s = t.size;
  if (mods.external) {
    // External gate on the manifold just ahead of the turbine.
    const feed = t.turbineIn.position.add(t.turbineIn.lookVector.mul(0.18));
    const body = feed.add(Y.mul(0.22));
    P.pipe(sb, [feed, body.sub(Y.mul(0.08))], 0.12, L.steel, { name: "GateFeed", glow: true });
    P.cyl(sb, body, Y, 0.14, 0.2, L.castAluminum, { name: "WastegateBody" });
    P.boltCircle(sb, body.sub(Y.mul(0.07)), Y, 0.12, 2, 0.03, "Studs");
    P.cyl(sb, body.add(Y.mul(0.12)), Y, 0.1, 0.24, mods.vented ? L.red : L.blue, { name: "WastegateDome" });
    const valve = P.cyl(sb, body.sub(Y.mul(0.02)), Y, 0.02, 0.1, L.steel, { name: "GateValve", shadow: false });
    P.mover(sb, valve, { kind: "channel", channel: "wastegate", slide: Y.mul(0.04) });
    if (mods.vented) {
      // Screamer pipe vents straight to atmosphere.
      const tip = body.add(X.mul(0.35)).add(Y.mul(0.55));
      P.pipe(sb, [body.add(X.mul(0.08)), body.add(X.mul(0.3)), tip], 0.11, L.steel, { name: "ScreamerPipe", glow: true });
      P.anchor(sb, "WastegateVent", CF.lookAt(tip, tip.add(Y)));
    } else {
      // Dump tube rejoins the downpipe.
      const join = t.turbineOut.position.add(t.turbineOut.lookVector.mul(0.3)).sub(Y.mul(0.25));
      P.pipe(sb, [body.add(X.mul(0.08)), body.add(X.mul(0.25)), join.add(X.mul(0.1)), join], 0.1, L.steel, {
        name: "DumpTube",
        glow: true,
      });
      P.anchor(sb, "WastegateVent", CF.lookAt(join, join.add(t.turbineOut.lookVector)));
    }
  } else {
    // Internal gate: actuator can on the compressor bracket and a rod.
    const can = t.compressor.sub(Y.mul(s * 0.7)).add(X.mul(s * 0.1));
    P.cyl(sb, can, t.axis, s * 0.16, s * 0.34, L.steel, { name: "Actuator" });
    for (const sgn of [-1, 1]) P.bolt(sb, can.add(Y.mul(s * 0.17)).add(t.axis.mul(sgn * s * 0.05)), Y, 0.025, "Bolts");
    const rod = P.pipe(sb, [can.sub(t.axis.mul(s * 0.08)), t.turbine.sub(Y.mul(s * 0.45))], 0.02, L.steel, {
      name: "ActuatorRod",
      shadow: false,
    });
    for (const part of rod) P.mover(sb, part, { kind: "channel", channel: "wastegate", slide: t.axis.neg().mul(0.03) });
    P.anchor(sb, "WastegateVent", t.turbineOut);
  }
  if (mods.solenoid) {
    const sol = t.compressor.add(Y.mul(s * 0.8)).add(X.mul(0.1));
    P.box(sb, v(0.1, 0.08, 0.12), CF.at(sol), L.plastic, { name: "BoostSolenoid" });
    P.pipe(sb, [sol, sol.sub(Y.mul(0.2)), t.compressor.add(Y.mul(s * 0.45))], 0.02, L.rubber, { name: "VacuumLine", shadow: false });
  }
  sb.explode = X.mul(2.9).add(Y.mul(1.0));
}

export function buildBlowOff(sb: SlotBuild, ctx: Ctx): void {
  const d = ctx.plan;
  sb.approach = Y;
  const kind = ctx.part.mods.kind;
  if (kind === "None" || d.turbos.length === 0 || !d.intercoolerKind) return;
  // Recompute the mount point exactly as the intercooler piping does.
  const coldRoute = route(d.icOut, d.throttle, 0.25);
  const a = coldRoute[coldRoute.length - 3];
  const b2 = coldRoute[coldRoute.length - 2];
  const mount = a.lerp(b2, 0.5).add(Y.mul(d.b * 0.3));
  const scale = kind === "Race" ? 1.3 : 1;
  const look: Look = kind === "Race" ? L.billet : kind === "Hybrid" ? L.red : L.castAluminum;
  P.cyl(sb, mount.add(Y.mul(0.08)), Y, 0.16, 0.2 * scale, look, { name: "BovBody" });
  P.boltCircle(sb, mount.add(Y.mul(0.01)), Y, 0.14 * scale, 2, 0.025, "Bolts", Math.PI / 2);
  const piston = P.cyl(sb, mount.add(Y.mul(0.2)), Y, 0.08, 0.16 * scale, L.machined, { name: "BovPiston", shadow: false });
  P.mover(sb, piston, { kind: "channel", channel: "bov", slide: Y.mul(0.05) });
  P.pipe(sb, [mount.add(Y.mul(0.22)), mount.add(Y.mul(0.32)).sub(X.mul(0.15))], 0.02, L.rubber, { name: "VacuumLine", shadow: false });
  if (kind === "Recirculating") {
    // Return hose back to the compressor inlet side.
    const t = d.turbos[0];
    const back = t.compIn.position.add(t.compIn.lookVector.mul(0.2)).add(Y.mul(0.1));
    P.pipe(sb, [mount.add(X.mul(0.1)), mount.add(X.mul(0.1)).add(Y.mul(0.15)), back.add(Y.mul(0.3)), back], 0.08, L.rubber, {
      name: "ReturnHose",
    });
    P.anchor(sb, "Bov", CF.lookAt(back, back.add(Y)));
  } else {
    const vent = mount.add(Y.mul(0.22)).add(X.mul(0.12));
    P.cyl(sb, vent, X, 0.08, 0.12 * scale, look, { name: "BovTrumpet" });
    P.anchor(sb, "Bov", CF.lookAt(vent, vent.add(X)));
  }
  sb.explode = Y.mul(1.6).sub(X.mul(0.6));
}

export function buildExhaustPiping(sb: SlotBuild, ctx: Ctx): void {
  const d = ctx.plan;
  sb.approach = Y.neg();
  const mods = ctx.part.mods;
  const dia = d.pipeDiameter;
  const look: Look = (mods.diameter ?? 2.5) >= 3.5 ? L.titanium : ctx.part.id === "pipe_stock" ? L.steel : L.polished;
  const merge = d.mergePoint;
  for (const src of exhaustSources(d)) {
    const p0 = src.position;
    P.boltCircle(sb, p0.add(src.lookVector.mul(0.02)), src.lookVector, dia * 0.78, 3, 0.035, "Studs");
    const p1 = p0.add(src.lookVector.mul(0.15));
    const p2 = v(p1.x, merge.y, p1.z);
    const p3 = v(p1.x, merge.y, merge.z);
    P.pipe(sb, [p0, p1, p2, p3, merge], dia, look, { name: "Downpipe", glow: true });
  }
  // Main run out toward the aisle with the catalyst/DPF and resonator.
  const runEnd = d.mufflerIn;
  P.pipe(sb, [merge, runEnd], dia, look, { name: "MidPipe" });
  const catalyst = mods.catalyst;
  if (catalyst && catalyst !== "None") {
    const catLength = catalyst === "DPF" ? 0.8 : 0.45;
    const catD = dia * (catalyst === "DPF" ? 2.3 : 1.7);
    P.cyl(sb, merge.add(X.mul(0.55)), X, catLength, catD, L.heatShield, { name: catalyst === "DPF" ? "Dpf" : "Catalyst" });
  }
  const res = mods.resonator;
  if (res && res !== "None") {
    const resD = dia * (res === "Chambered" ? 1.8 : res === "Helmholtz" ? 1.6 : 1.35);
    const resLength = res === "Helmholtz" ? 0.3 : 0.5;
    P.cyl(sb, merge.add(X.mul(1.35)), X, resLength, resD, L.polished, { name: "Resonator" });
    if (res === "Helmholtz") {
      P.cyl(sb, merge.add(X.mul(1.35)).add(Z.mul(resD * 0.7)), Z, resD * 0.5, resD, L.polished, { name: "HelmholtzChamber" });
    }
  }
  // Hangers to the floor keep the run supported.
  for (const frac of [0.3, 0.85]) {
    const p = merge.lerp(runEnd, frac);
    P.box(sb, v(0.04, p.y - d.floorY, 0.04), CF.at(p.x, (p.y + d.floorY) / 2, p.z), L.darkSteel, { name: "Hanger", shadow: false });
  }
  P.anchor(sb, "PipeEnd", CF.lookAt(runEnd, runEnd.add(X)));
  sb.explode = Y.neg().mul(1.5).add(X.mul(0.6));
}

const TIP_LAYOUT: Record<string, { offsets: V3[]; scale: number }> = {
  SingleRound: { offsets: [V3.zero], scale: 1.1 },
  DualRound: { offsets: [Z.mul(-0.22), Z.mul(0.22)], scale: 1.0 },
  QuadRound: {
    offsets: [
      Z.mul(-0.32).sub(Y.mul(0.08)),
      Z.mul(-0.12).sub(Y.mul(0.08)),
      Z.mul(0.12).sub(Y.mul(0.08)),
      Z.mul(0.32).sub(Y.mul(0.08)),
    ],
    scale: 0.8,
  },
  TitaniumBurnt: { offsets: [Z.mul(-0.2), Z.mul(0.2)], scale: 1.15 },
  Straight: { offsets: [V3.zero], scale: 1.0 },
};

export function buildMuffler(sb: SlotBuild, ctx: Ctx): void {
  const d = ctx.plan;
  sb.approach = X;
  const mods = ctx.part.mods;
  const kind: string = mods.kind ?? "Stock";
  const dia = d.pipeDiameter;
  const start = d.mufflerIn;
  const tips: string = mods.tips ?? "SingleRound";
  const layout = TIP_LAYOUT[tips] ?? TIP_LAYOUT.SingleRound;
  const tipLook = tips === "TitaniumBurnt" ? L.burntTitanium : L.chrome;
  let canEnd: V3;
  if (kind === "Delete") {
    // Straight pipe in place of the muffler.
    canEnd = start.add(X.mul(0.9));
    P.pipe(sb, [start, canEnd], dia, L.polished, { name: "StraightPipe" });
    P.clamp(sb, start.add(X.mul(0.03)), X, dia);
  } else {
    const caseScale: number = ctx.part.visual?.caseScale ?? 1;
    const length = (kind === "StraightThrough" ? 1.3 : kind === "Performance" ? 1.0 : 1.1) * caseScale;
    const center = start.add(X.mul(length / 2 + 0.06));
    const look: Look = kind === "Titanium" ? L.burntTitanium : kind === "Stock" || kind === "Touring" ? L.steel : L.polished;
    if (kind === "Stock" || kind === "Touring") {
      // Oval case: a box with rounded edges.
      P.box(sb, v(length, dia * 2.2 * caseScale, dia * 3.4 * caseScale), CF.at(center), look, { name: "MufflerCase" });
      for (const sz of [-1, 1]) {
        P.cyl(sb, center.add(Z.mul(sz * dia * 1.7 * caseScale)), X, length, dia * 2.2 * caseScale, look, { name: "MufflerEdge" });
      }
    } else {
      P.cyl(sb, center, X, length, dia * (kind === "StraightThrough" ? 2.0 : 2.6), look, { name: "MufflerCase" });
    }
    P.clamp(sb, start.add(X.mul(0.03)), X, dia);
    canEnd = center.add(X.mul(length / 2));
  }
  layout.offsets.forEach((off, i) => {
    const base = canEnd.add(off);
    const tipEnd = base.add(X.mul(0.42));
    const tipD = dia * 1.35 * layout.scale;
    if (tips !== "Straight") {
      P.cyl(sb, base.add(X.mul(0.21)), X, 0.42, tipD, tipLook, { name: "Tip", glow: false });
      P.cyl(sb, tipEnd.sub(X.mul(0.01)), X, 0.02, tipD * 0.86, L.graphite, { name: "TipSoot", shadow: false });
    } else {
      P.cyl(sb, base.add(X.mul(0.21)), X, 0.42, dia, L.polished, { name: "Tip" });
    }
    P.anchor(sb, "ExhaustTip" + (i + 1), CF.lookAt(tipEnd, tipEnd.add(X)));
  });
  P.box(sb, v(0.04, canEnd.y - d.floorY, 0.04), CF.at(canEnd.x - 0.3, (canEnd.y + d.floorY) / 2, canEnd.z), L.darkSteel, {
    name: "Hanger",
    shadow: false,
  });
  sb.explode = X.mul(1.6).sub(Y.mul(0.6));
}
