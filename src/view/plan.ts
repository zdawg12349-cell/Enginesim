// Shared placement plan for one engine build: envelope dimensions plus where
// the plumbing goes (throttle, plenum, turbos, intercooler, radiator, the
// exhaust run and its exits). Every slot builder reads the same plan, so a
// pipe built by one slot always meets the flange built by another, and
// rebuilding one slot never needs the others' parts.

import { getPart, type PartDef } from "../data/parts";
import { clamp } from "../util/math";
import { STUDS_PER_MM, type Layout } from "./engineGeometry";
import { CF, V3 } from "./math3d";

export interface Turbo {
  index: number; // 1-based
  role: "Single" | "Twin" | "HP" | "LP";
  size: number;
  center: V3;
  axis: V3;
  compressor: V3;
  turbine: V3;
  compIn: CF;
  compOut: CF;
  turbineIn: CF;
  turbineOut: CF;
  bank?: number;
}

export interface PlanData {
  layout: Layout;
  b: number;
  headWidth: number;
  headHeight: number;
  coverHeight: number;
  blockWidth: number;
  blockBottom: number;
  panDepth: number;
  panBottom: number;
  xMin: number;
  xMax: number;
  yTop: number;
  timingZ: number;
  coverZ: number;
  pulleyZ: number;
  scale: number;
  housingHalfX: number;
  housingHalfY: number;
  plate: number;
  config: string;
  itb: boolean;
  diesel: boolean;
  turbos: Turbo[];
  collectors: CF[];
  throttle: CF;
  plenumCenter: V3;
  plenumSize: V3;
  /** Indexed by cylinder/rotor number (index 0 unused). */
  runnerPorts: CF[];
  exhaustPorts: CF[];
  radiatorCenter: V3;
  radiatorSize: V3;
  fanCenter: V3;
  intercoolerKind?: "Pipes" | "AirToWater" | "TopMount" | "Front";
  intercoolerCenter: V3;
  intercoolerSize: V3;
  icIn: CF;
  icOut: CF;
  mergePoint: V3;
  exhaustLow: number;
  pipeDiameter: number;
  mufflerIn: V3;
  floorY: number;
  ecuCenter: V3;
}

export function partOf(installed: Record<string, string>, slot: string): PartDef | undefined {
  return getPart(installed[slot]);
}

/** Housing diameter for a turbo unit from its compressor flow capacity. */
export function turboSize(unit: { flowMax?: number }): number {
  return 0.26 + 0.8 * Math.sqrt(Math.max(unit.flowMax ?? 0.2, 0.05));
}

function turboFrame(index: number, role: Turbo["role"], size: number, center: V3, axis: V3, outward: V3, bank?: number): Turbo {
  // outward: direction from the engine toward the turbo (the manifold feeds
  // the turbine from the opposite direction).
  const up = V3.Y;
  const turbine = center.sub(axis.mul(size * 0.42));
  const compressor = center.add(axis.mul(size * 0.45));
  return {
    index,
    role,
    size,
    center,
    axis,
    compressor,
    turbine,
    compIn: CF.lookAt(compressor.add(axis.mul(size * 0.42)), compressor.add(axis.mul(size * 2))),
    compOut: CF.lookAt(compressor.add(up.mul(size * 0.62)), compressor.add(up.mul(size * 2))),
    turbineIn: CF.lookAt(turbine.sub(outward.mul(size * 0.52)), turbine.sub(outward.mul(size * 2))),
    turbineOut: CF.lookAt(turbine.sub(axis.mul(size * 0.36)), turbine.sub(axis.mul(size * 2))),
    bank,
  };
}

export function compute(g: Layout, installed: Record<string, string>): PlanData {
  const isRotary = g.isRotary;
  const b = g.bore;
  const scale = clamp(g.length / 2.2, 0.8, 1.6);
  const d: PlanData = {
    layout: g,
    b,
    headWidth: b * 1.62,
    headHeight: g.headHeight,
    coverHeight: g.cams === "OHV" ? b * 0.34 : b * 0.3,
    blockWidth: b * 1.5,
    blockBottom: -g.sumpDepth,
    panDepth: b * 0.8,
    panBottom: 0,
    xMin: 0,
    xMax: 0,
    yTop: 0,
    timingZ: g.zFront - 0.05,
    coverZ: g.zFront - 0.13,
    pulleyZ: g.zFront - 0.3,
    scale,
    housingHalfX: 0,
    housingHalfY: 0,
    plate: 0,
    config: "NA",
    itb: false,
    diesel: g.isDiesel,
    turbos: [],
    collectors: [],
    throttle: CF.identity,
    plenumCenter: V3.zero,
    plenumSize: V3.one,
    runnerPorts: [],
    exhaustPorts: [],
    radiatorCenter: V3.zero,
    radiatorSize: V3.one,
    fanCenter: V3.zero,
    intercoolerKind: undefined,
    intercoolerCenter: V3.zero,
    intercoolerSize: V3.one,
    icIn: CF.identity,
    icOut: CF.identity,
    mergePoint: V3.zero,
    exhaustLow: 0,
    pipeDiameter: 0.3,
    mufflerIn: V3.zero,
    floorY: -4.2,
    ecuCenter: V3.zero,
  };
  const lube = partOf(installed, "Lubrication");
  if (lube && lube.id === "oil_drysump") d.panDepth = b * 0.36;

  // Envelope.
  if (isRotary) {
    const reach = g.rotorRadius + g.eccentricity;
    d.housingHalfX = reach * 0.84;
    d.housingHalfY = reach * 1.12;
    d.plate = g.rotorWidth * 0.55;
    d.blockBottom = -d.housingHalfY * 1.04;
    d.xMin = -d.housingHalfX * 1.12;
    d.xMax = d.housingHalfX * 1.12;
    d.yTop = d.housingHalfY * 1.08;
    d.timingZ = g.zFront - 0.04;
    d.coverZ = g.zFront - 0.1;
    d.pulleyZ = g.zFront - 0.24;
  } else {
    let xMin = -g.crankcaseWidth / 2;
    let xMax = g.crankcaseWidth / 2;
    let yTop = g.deck;
    for (const bank of g.banks) {
      const top = g.deck + d.headHeight + d.coverHeight;
      for (const along of [g.deck, top]) {
        for (const across of [-d.headWidth / 2, d.headWidth / 2]) {
          const p = bank.axis.mul(along).add(bank.side.mul(across));
          xMin = Math.min(xMin, p.x);
          xMax = Math.max(xMax, p.x);
          yTop = Math.max(yTop, p.y);
        }
      }
    }
    d.xMin = xMin;
    d.xMax = xMax;
    d.yTop = yTop;
  }
  d.panBottom = d.blockBottom - d.panDepth;
  d.floorY = -4.2;

  // Ports.
  if (!isRotary) {
    for (const c of g.cylinders) {
      if (!c) continue;
      const base = new V3(0, 0, c.z);
      const inPos = base.add(c.axis.mul(g.deck + d.headHeight * 0.45)).sub(c.side.mul(d.headWidth / 2));
      const exPos = base.add(c.axis.mul(g.deck + d.headHeight * 0.4)).add(c.side.mul(d.headWidth / 2));
      d.runnerPorts[c.index] = CF.lookAt(inPos, inPos.sub(c.side));
      d.exhaustPorts[c.index] = CF.lookAt(exPos, exPos.add(c.side));
    }
  } else {
    for (const rotor of g.rotors) {
      if (!rotor) continue;
      const inPos = new V3(-d.housingHalfX, -d.housingHalfY * 0.25, rotor.z);
      const exPos = new V3(d.housingHalfX, -d.housingHalfY * 0.3, rotor.z);
      d.runnerPorts[rotor.index] = CF.lookAt(inPos, inPos.sub(V3.X));
      d.exhaustPorts[rotor.index] = CF.lookAt(exPos, exPos.add(V3.X));
    }
  }

  // Intake: plenum and throttle.
  const intake = partOf(installed, "IntakeManifold");
  d.itb = intake !== undefined && intake.mods.itb === true;
  const arch = g.architecture;
  const plenumLength = Math.max(g.length * 0.72, 0.8);
  if (arch === "V") {
    let valleyTop = 0;
    for (const bank of g.banks) valleyTop = Math.max(valleyTop, bank.axis.mul(g.deck + d.headHeight).y);
    d.plenumCenter = new V3(0, valleyTop + b * 0.45, 0);
    d.plenumSize = new V3(b * 1.1, b * 0.7, plenumLength);
  } else if (arch === "Boxer") {
    d.plenumCenter = new V3(0, g.crankcaseWidth * 0.5 + b * 0.9, 0);
    d.plenumSize = new V3(b * 1.2, b * 0.6, plenumLength);
  } else {
    d.plenumCenter = new V3(d.xMin - b * 0.75, (g.deck + d.headHeight * 0.3) * (isRotary ? 0.4 : 1), 0);
    d.plenumSize = new V3(b * 0.8, b * 1.0, plenumLength);
  }
  const throttlePos = d.plenumCenter.sub(V3.Z.mul(d.plenumSize.z / 2 + b * 0.22));
  d.throttle = CF.lookAt(throttlePos, throttlePos.sub(V3.Z));

  // Turbo arrangement.
  const turboPart = partOf(installed, "Turbo");
  const manifold = partOf(installed, "ExhaustManifold");
  let config = "NA";
  if (turboPart) {
    config = turboPart.mods.config ?? "NA";
  } else if (manifold) {
    const mount = manifold.mods.mount;
    config = mount === "Single" || mount === "Twin" || mount === "Compound" ? mount : "NA";
  }
  d.config = config;
  const units: { flowMax?: number }[] = turboPart && Array.isArray(turboPart.mods.turbos) ? turboPart.mods.turbos : [];
  const sizeOf = (i: number, fallback: number): number => {
    const unit = units[i - 1];
    return unit ? turboSize(unit) : fallback;
  };
  const front = V3.Z.neg();
  const exhaustX = d.xMax;
  if (config === "Single" || config === "Compound") {
    const s = sizeOf(config === "Compound" ? 2 : 1, 0.62);
    let center: V3;
    let outward = V3.X;
    if (arch === "Boxer") {
      center = new V3(b * 0.4, d.panBottom - s * 0.6, g.zFront + s * 0.6);
      outward = V3.Y.neg();
    } else {
      center = new V3(exhaustX + s * 0.55 + 0.12, isRotary ? 0 : g.deck * 0.42, g.length * 0.08);
    }
    d.turbos.push(turboFrame(1, config === "Compound" ? "LP" : "Single", s, center, front, outward));
    if (config === "Compound") {
      const hs = sizeOf(1, 0.5);
      const hpCenter = center.add(V3.Y.mul(s * 0.5 + hs * 0.55 + 0.08));
      d.turbos.push(turboFrame(2, "HP", hs, hpCenter, front, outward));
    }
  } else if (config === "Twin") {
    if (arch === "V" || arch === "Boxer") {
      g.banks.forEach((bank, i) => {
        const bankIndex = i + 1;
        const s = sizeOf(bankIndex, 0.52);
        const sideSign = bank.phi < 0 ? -1 : 1;
        const x = sideSign < 0 ? d.xMin - s * 0.55 - 0.12 : d.xMax + s * 0.55 + 0.12;
        const y = arch === "Boxer" ? d.panBottom - s * 0.5 : g.deck * 0.15;
        const center = new V3(x, y, g.length * 0.08);
        const outward = arch === "Boxer" ? V3.Y.neg() : V3.X.mul(sideSign);
        d.turbos.push(turboFrame(bankIndex, "Twin", s, center, front, outward, bankIndex));
      });
    } else {
      for (let i = 1; i <= 2; i++) {
        const s = sizeOf(i, 0.52);
        const z = (i === 1 ? -1 : 1) * g.length * 0.26;
        const center = new V3(exhaustX + s * 0.55 + 0.12, isRotary ? 0 : g.deck * 0.38, z);
        d.turbos.push(turboFrame(i, "Twin", s, center, front, V3.X));
      }
    }
  }

  // Manifold collectors: where the exhaust leaves the manifold.
  if (config === "NA") {
    for (const bank of g.banks) {
      let pos: V3;
      if (arch === "Boxer") {
        pos = new V3(bank.axis.x * (g.deck + d.headHeight * 0.5), -d.headWidth / 2 - b * 0.9, 0);
      } else if (isRotary) {
        pos = new V3(d.xMax + b * 0.35, -d.housingHalfY * 0.6, 0);
      } else {
        const sideSign = bank.phi < 0 ? -1 : 1;
        const x = sideSign < 0 ? d.xMin - b * 0.45 : d.xMax + b * 0.45;
        pos = new V3(x, g.deck * 0.05, (bank.zMin + bank.zMax) / 2);
      }
      d.collectors.push(CF.lookAt(pos, pos.sub(V3.Y)));
    }
  } else {
    // Feed the first-stage turbine(s).
    for (const t of d.turbos) if (t.role !== "LP") d.collectors.push(t.turbineIn);
  }

  // Radiator, fan, intercooler.
  const cooling = partOf(installed, "Cooling");
  const radiator = cooling ? (cooling.mods.radiator ?? 1) : 1;
  const radWidth = (0.95 + 0.25 * radiator) * scale;
  const radHeight = (0.85 + 0.18 * radiator) * scale;
  d.radiatorSize = new V3(radWidth, radHeight, 0.16 + 0.04 * radiator);
  d.radiatorCenter = new V3(0, radHeight * 0.18, d.pulleyZ - 1.15);
  d.fanCenter = new V3(0, d.radiatorCenter.y, d.pulleyZ - 0.55);
  const ic = partOf(installed, "Intercooler");
  if (config !== "NA" && ic) {
    const volume = ic.mods.volume ?? 1;
    if (ic.id === "ic_pipes") d.intercoolerKind = "Pipes";
    else if (ic.mods.airToWater) d.intercoolerKind = "AirToWater";
    else if (ic.id === "ic_topmount") d.intercoolerKind = "TopMount";
    else d.intercoolerKind = "Front";
    if (d.intercoolerKind === "Front") {
      const w = (1.2 + 0.45 * volume) * scale;
      d.intercoolerSize = new V3(w, (0.42 + 0.14 * volume) * scale, 0.16 + 0.03 * volume);
      d.intercoolerCenter = new V3(0, -radHeight * 0.32, d.radiatorCenter.z - 0.42);
      const half = d.intercoolerSize.x / 2;
      const inPos = d.intercoolerCenter.add(new V3(half + 0.08, 0, 0));
      const outPos = d.intercoolerCenter.sub(new V3(half + 0.08, 0, 0));
      d.icIn = CF.lookAt(inPos, inPos.add(V3.X));
      d.icOut = CF.lookAt(outPos, outPos.sub(V3.X));
    } else if (d.intercoolerKind === "TopMount") {
      d.intercoolerSize = new V3(b * 1.6 * scale, 0.14, (0.55 + 0.3 * volume) * scale);
      d.intercoolerCenter = new V3(0, d.yTop + 0.3, -g.length * 0.12);
      const inPos = d.intercoolerCenter.add(new V3(d.intercoolerSize.x / 2 + 0.06, 0, 0));
      const outPos = d.intercoolerCenter.sub(new V3(d.intercoolerSize.x / 2 + 0.06, 0, 0));
      d.icIn = CF.lookAt(inPos, inPos.add(V3.X));
      d.icOut = CF.lookAt(outPos, outPos.sub(V3.X));
    } else if (d.intercoolerKind === "AirToWater") {
      d.intercoolerSize = new V3(b * 0.7, b * 0.8, (0.45 + 0.2 * volume) * scale);
      d.intercoolerCenter = d.throttle.position.add(new V3(0, 0, -d.intercoolerSize.z / 2 - b * 0.4));
      const inPos = d.intercoolerCenter.sub(V3.Z.mul(d.intercoolerSize.z / 2 + 0.05));
      const outPos = d.intercoolerCenter.add(V3.Z.mul(d.intercoolerSize.z / 2 + 0.05));
      d.icIn = CF.lookAt(inPos, inPos.sub(V3.Z));
      d.icOut = CF.lookAt(outPos, outPos.add(V3.Z));
    } else {
      // Plain charge pipes: the "intercooler" is a joiner in front of the engine.
      d.intercoolerSize = new V3(0.01, 0.01, 0.01);
      const joint = new V3(0, d.yTop + 0.25, g.zFront - 0.2);
      d.intercoolerCenter = joint;
      d.icIn = CF.lookAt(joint.add(V3.X.mul(0.05)), joint.add(V3.X));
      d.icOut = CF.lookAt(joint.sub(V3.X.mul(0.05)), joint.sub(V3.X));
    }
  }

  // Exhaust run: down below the sump, then out toward the aisle (+X).
  const pipe = partOf(installed, "ExhaustPiping");
  const inches = pipe ? (pipe.mods.diameter ?? 2.5) : 2.5;
  d.pipeDiameter = inches * 25.4 * STUDS_PER_MM * 1.05;
  let low = d.panBottom - 0.3 - d.pipeDiameter;
  for (const t of d.turbos) low = Math.min(low, t.center.y - t.size * 0.7 - 0.2);
  d.exhaustLow = low;
  d.mergePoint = new V3(Math.max(d.xMax, 0) + 0.5, low, g.length * 0.12);
  d.mufflerIn = d.mergePoint.add(V3.X.mul(2.0 * clamp(scale, 1, 1.3)));
  d.ecuCenter = new V3(d.xMin - 0.32, 0, g.zRear - 0.35);
  return d;
}
