// ECU tuning analysis: warnings, suggestions and tune comparisons.
//
// Uses the same combustion relationships as the simulation (knock limit,
// best-torque timing, injector and pump limits, structural ratings) so the
// advice matches what will actually happen on the dyno.

import * as Units from "../util/units";
import * as Combustion from "./combustion";
import { ve as volumetricEfficiency, type Spec } from "./buildModel";
import * as Ecu from "./ecu";

export type Level = "Danger" | "Warning" | "Info";

export interface Finding {
  level: Level;
  code: string;
  text: string;
  /** [row, col] map cells involved (0-based). */
  cells?: [number, number][];
  map?: "ignition" | "afr";
}

export const SCALAR_LABELS: Record<string, string> = {
  fuelType: "Fuel",
  revLimit: "Rev limit",
  limiterType: "Limiter type",
  idleRpm: "Idle RPM",
  throttleResponse: "Throttle response",
  fuelTrim: "Fuel trim",
  timingOffset: "Timing offset",
  boostOffset: "Boost offset",
  launchEnabled: "Launch control",
  launchRpm: "Launch RPM",
  launchRetard: "Launch retard",
  launchCut: "Launch cut type",
  decelFuelCut: "Decel fuel cut",
  overrunPops: "Overrun pops",
  antiLag: "Anti-lag",
  knockControl: "Knock control",
  overboostProtection: "Overboost protection",
  overboostLimit: "Overboost limit",
  camCrossover: "Cam crossover",
};

/** Charge-air temperature estimate (C) at a given manifold load for analysis. */
export function chargeTempEstimate(spec: Spec, load: number): number {
  const base = 25 + spec.iatDelta;
  if (load <= 1 || !spec.isTurbo) return base;
  const pr = load;
  const t2 = (base + 273.15) * (1 + (pr ** 0.2857 - 1) / 0.7) - 273.15;
  return t2 - spec.intercooler.effectiveness * (t2 - 25);
}

const int = (x: number) => String(Math.floor(x));

/** Analyse a tune for a built engine. Returns findings sorted by severity. */
export function analyze(spec: Spec, tune: Ecu.Tune): Finding[] {
  const findings: Finding[] = [];
  const push = (level: Level, code: string, text: string, cells?: [number, number][], map?: "ignition" | "afr") =>
    findings.push({ level, code, text, cells, map });
  const ctl = Ecu.resolve(spec, tune);
  const engine = spec.engine;
  const fuel = ctl.fuel;
  const rpmAxis = ctl.rpmAxis;
  const loadAxis = ctl.loadAxis;
  const tier = spec.ecuTier;

  if (ctl.fuelIncompatible)
    push(
      "Danger",
      "E85Injectors",
      "E85 selected but the fuel system is not flex-fuel compatible: the engine will run dangerously lean.",
    );

  // Highest load the engine can actually reach with this setup. The boost
  // table is searched over the usable rev range so a spike at any RPM is caught.
  let maxLoad = 1.0;
  let maxBoostTarget = 0;
  if (spec.isTurbo) {
    let tablePeak = 0;
    rpmAxis.forEach((rpm, c) => {
      if (rpm >= engine.idleRpm + 500 && rpm <= ctl.revLimit + 200) tablePeak = Math.max(tablePeak, ctl.boost[c]);
    });
    const target =
      spec.isDiesel || spec.wastegate.solenoid
        ? Math.max(spec.wastegate.spring, tablePeak) + ctl.boostOffset
        : spec.wastegate.spring;
    maxBoostTarget = target;
    maxLoad = (Units.P_ATM + target) / Units.P_ATM;
  }

  if (!spec.isDiesel) {
    // Ignition vs. predicted knock limit and best-torque timing.
    const knockCells: [number, number][] = [];
    const slowCells: [number, number][] = [];
    let worst = 0;
    let worstRpm = 0;
    let worstLoad = 0;
    loadAxis.forEach((load, r) => {
      if (load <= maxLoad + 0.15 && load >= 0.45) {
        rpmAxis.forEach((rpm, c) => {
          const timing = ctl.ignition[r][c] + ctl.timingOffset;
          const lambda = ctl.afr[r][c] / (1 + ctl.fuelTrim / 100);
          const kl = Combustion.knockLimit(
            spec,
            rpm,
            load,
            chargeTempEstimate(spec, load),
            92,
            fuel.octane,
            Math.min(lambda, 1.4),
          );
          const excess = timing - kl;
          if (excess > 0.5) {
            knockCells.push([r, c]);
            if (excess > worst) {
              worst = excess;
              worstRpm = rpm;
              worstLoad = load;
            }
          }
          const mbt = Combustion.mbtTiming(spec, rpm, load);
          if (timing < Math.min(mbt, kl) - 8 && rpm > engine.idleRpm + 500) slowCells.push([r, c]);
        });
      }
    });
    if (knockCells.length > 0) {
      push(
        worst > 4 ? "Danger" : "Warning",
        "KnockCells",
        `${knockCells.length} ignition cells exceed the predicted knock limit (worst +${worst.toFixed(1)} deg at ${int(worstRpm)} RPM, ${(worstLoad * Units.P_ATM).toFixed(0)} kPa). ` +
          (ctl.knockControl
            ? "Knock control will pull timing and power."
            : "Knock control is OFF: this will damage the engine."),
        knockCells,
        "ignition",
      );
      push(
        "Info",
        "KnockFix",
        "Reduce timing in the highlighted cells, lower intake temperature or run higher-octane fuel.",
      );
    }
    if (slowCells.length > 4) {
      push(
        "Info",
        "TimingConservative",
        `${slowCells.length} cells run well behind best-torque timing: there is power to gain by adding advance carefully.`,
        slowCells,
        "ignition",
      );
    }
    // Mixture under load.
    const leanCells: [number, number][] = [];
    const richCells: [number, number][] = [];
    loadAxis.forEach((load, r) => {
      if (load <= maxLoad + 0.15) {
        rpmAxis.forEach((_rpm, c) => {
          const lambda = ctl.afr[r][c] / (1 + ctl.fuelTrim / 100);
          if (load >= 0.9 && lambda > (load > 1.05 ? 0.86 : 0.95)) leanCells.push([r, c]);
          else if (lambda < 0.72) richCells.push([r, c]);
        });
      }
    });
    if (leanCells.length > 0)
      push(
        "Danger",
        "LeanCells",
        `${leanCells.length} full-load cells are lean for this load: exhaust and piston temperatures will climb.`,
        leanCells,
        "afr",
      );
    if (richCells.length > 0)
      push(
        "Info",
        "RichCells",
        `${richCells.length} cells are richer than lambda 0.72: power and economy suffer, EGT drops.`,
        richCells,
        "afr",
      );
    if (!ctl.knockControl)
      push("Warning", "KnockOff", "Knock control is disabled. The ECU will not protect the engine from detonation.");
  } else {
    // Diesel: smoke limit and injection timing.
    const smoky: [number, number][] = [];
    loadAxis.forEach((_l, r) => {
      rpmAxis.forEach((_rpm, c) => {
        if (ctl.afr[r][c] < 1.12) smoky.push([r, c]);
      });
    });
    if (smoky.length > 0)
      push(
        "Warning",
        "SmokeLimit",
        `${smoky.length} smoke-limit cells are below lambda 1.12: heavy smoke and high exhaust temperatures.`,
        smoky,
        "afr",
      );
    const early: [number, number][] = [];
    loadAxis.forEach((pedal, r) => {
      rpmAxis.forEach((rpm, c) => {
        const mbt = Combustion.mbtTiming(spec, rpm, pedal);
        if (ctl.ignition[r][c] + ctl.timingOffset > mbt + 5) early.push([r, c]);
      });
    });
    if (early.length > 0)
      push(
        "Warning",
        "EarlyInjection",
        `${early.length} injection-timing cells are far ahead of optimum: harsh combustion and high cylinder pressure.`,
        early,
        "ignition",
      );
  }

  // Rev limit vs. mechanical limits.
  if (ctl.revLimit > spec.rodRpmLimit)
    push(
      "Danger",
      "RevRods",
      `Rev limit ${int(ctl.revLimit)} RPM is above the bottom end's safe limit (${int(spec.rodRpmLimit)} RPM).`,
    );
  if (!spec.isRotary && ctl.revLimit > spec.valveFloatRpm)
    push(
      "Danger",
      "RevFloat",
      `Rev limit ${int(ctl.revLimit)} RPM is above valve float (${int(spec.valveFloatRpm)} RPM). Fit stiffer valve springs.`,
    );
  if (spec.isRotary && ctl.revLimit > spec.sealRpmLimit)
    push(
      "Danger",
      "RevSeals",
      `Rev limit ${int(ctl.revLimit)} RPM is above the apex seals' limit (${int(spec.sealRpmLimit)} RPM).`,
    );
  if (ctl.revLimit > spec.timingRpmLimit)
    push("Warning", "RevTiming", `Rev limit is above the timing drive's rating (${int(spec.timingRpmLimit)} RPM).`);

  // Airflow, fuel capacity and cylinder pressure at the predicted peak.
  const peakRpm = Math.min(ctl.revLimit, spec.flowPeakRpm + 1500);
  const ve = volumetricEfficiency(spec, peakRpm, spec.variableCam ? ctl.camCrossover : undefined);
  const tChargeK = chargeTempEstimate(spec, maxLoad) + 273.15;
  const airflow =
    ((((ve * spec.displacement) / 1000) * (maxLoad * Units.P_ATM * 1000)) / (Units.R_AIR * tChargeK)) * (peakRpm / 120);
  if (!spec.isDiesel) {
    const lambda = Ecu.lookupMap(ctl, "afr", peakRpm, maxLoad) / (1 + ctl.fuelTrim / 100);
    const fuelNeed = airflow / (fuel.stoich * lambda);
    const capacity = Math.min(spec.injectorKgsMax ?? 0, spec.pumpKgs);
    if (fuelNeed > capacity) {
      push(
        "Danger",
        "FuelCapacity",
        `The fuel system can supply ${((capacity / fuelNeed) * 100).toFixed(0)}% of the fuel needed at ${int(peakRpm)} RPM: fit larger injectors or a bigger pump.`,
      );
    } else if (fuelNeed > capacity * 0.9) {
      push(
        "Warning",
        "FuelHeadroom",
        "Injectors are close to their limit at peak airflow. Leave headroom before adding boost.",
      );
    }
  }
  // Cylinder pressure: rough indicated torque per litre at the boost peak.
  const eta = Combustion.indicatedEfficiency(spec, spec.compression);
  let specificTorque =
    ((((((ve * maxLoad * Units.P_ATM * 1000) / (Units.R_AIR * tChargeK) / fuel.stoich) * fuel.lhv * 1e6 * eta * 1.02) /
      (4 * Math.PI)) /
      1000));
  if (spec.isDiesel) specificTorque *= 0.85;
  const weakest = Math.min(spec.blockCapacity, spec.gasketCapacity, spec.pistonCapacity, spec.rodCapacity);
  if (specificTorque > weakest) {
    push(
      "Danger",
      "Pressure",
      `Predicted cylinder load (${int(specificTorque)} Nm/L) exceeds the weakest internal rating (${int(weakest)} Nm/L). Strengthen the block, gasket, pistons or rods.`,
    );
  } else if (specificTorque > weakest * 0.9) {
    push("Warning", "PressureMargin", "Cylinder load is within 10% of the internals' rating. Proceed carefully.");
  }

  // Ignition energy: the spark is blown out above a certain cylinder load.
  if (!spec.isDiesel) {
    const blowoutLoad = 2.0 * spec.coilEnergy * (spec.isRotary ? 0.9 : 1);
    if (maxLoad > blowoutLoad)
      push(
        "Warning",
        "SparkBlowout",
        `Above about ${int((blowoutLoad - 1) * Units.P_ATM)} kPa of boost this ignition system misfires (spark blowout) and power falls away. Fit a stronger ignition system.`,
      );
  }

  // Exhaust temperature at the predicted power peak with this map.
  {
    const timing = spec.isDiesel ? 0 : Ecu.lookupMap(ctl, "ignition", peakRpm, maxLoad) + ctl.timingOffset;
    const mbt = spec.isDiesel ? 0 : Combustion.mbtTiming(spec, peakRpm, maxLoad);
    const lambda = spec.isDiesel
      ? Ecu.lookupMap(ctl, "afr", peakRpm, 1)
      : Ecu.lookupMap(ctl, "afr", peakRpm, maxLoad) / (1 + ctl.fuelTrim / 100);
    const egt = Combustion.egtTarget(spec, lambda, maxLoad, timing, mbt, 0);
    if (egt > spec.egtLimit)
      push(
        "Warning",
        "EgtHigh",
        `Expected exhaust temperature near ${int(peakRpm)} RPM is about ${int(egt)} C, above the ${int(spec.egtLimit)} C the pistons tolerate. Richen the mixture, add timing (if knock allows) or reduce boost.`,
      );
  }

  // Turbo capability vs. boost target.
  if (spec.isTurbo) {
    let prMax = 1;
    if (spec.turboConfig === "Compound") {
      for (const unit of spec.turbos) prMax *= unit.prMax;
    } else {
      for (const unit of spec.turbos) prMax = Math.max(prMax, unit.prMax);
    }
    if (maxLoad > prMax * 0.92)
      push(
        "Warning",
        "TurboLimit",
        `The boost target needs a pressure ratio of ${maxLoad.toFixed(2)}; this turbo tops out near ${prMax.toFixed(2)}.`,
      );
    if (!ctl.overboostProtection) {
      push("Warning", "OverboostOff", "Overboost protection is disabled.");
    } else if (ctl.overboostLimit !== undefined && maxBoostTarget + 5 > ctl.overboostLimit) {
      push(
        "Warning",
        "OverboostCut",
        `The boost target reaches ${int(maxBoostTarget + 0.5)} kPa but overboost protection cuts at ${int(ctl.overboostLimit + 0.5)} kPa: power will be cut. Raise the overboost limit or lower the boost.`,
      );
    }
    if (!spec.wastegate.solenoid && !spec.isDiesel && tier >= 1)
      push(
        "Info",
        "NoSolenoid",
        "Boost is set by the wastegate spring. Fit an electronic boost controller to use the boost table.",
      );
  }

  if (ctl.antiLag)
    push(
      "Warning",
      "AntiLag",
      "Anti-lag keeps the turbo spinning by burning fuel in the exhaust manifold: turbo wear and very high EGT.",
    );
  if (tier <= 0) push("Info", "LockedEcu", "The factory ECU is locked. Fit a piggyback, standalone or race ECU to tune it.");
  else if (tier === 1)
    push(
      "Info",
      "Piggyback",
      "A piggyback ECU can only offset the factory maps. Fit a standalone ECU for full map control.",
    );

  const order: Record<Level, number> = { Danger: 1, Warning: 2, Info: 3 };
  findings.sort((a, b) => {
    if (order[a.level] === order[b.level]) return a.code < b.code ? -1 : a.code > b.code ? 1 : 0;
    return order[a.level] - order[b.level];
  });
  return findings;
}

export interface ScalarChange {
  key: string;
  label: string;
  from: unknown;
  to: unknown;
}

export interface TuneDiff {
  scalars: ScalarChange[];
  ignitionCells: number;
  ignitionMaxDelta: number;
  afrCells: number;
  afrMaxDelta: number;
  boostCells: number;
  dieselFuelCells: number;
  changed: number;
}

/** Lists what changed between two tunes (for the current-vs-previous view). */
export function diff(previous: Ecu.Tune, current: Ecu.Tune): TuneDiff {
  const scalars: ScalarChange[] = [];
  const prev = previous as unknown as Record<string, unknown>;
  const cur = current as unknown as Record<string, unknown>;
  for (const [key, label] of Object.entries(SCALAR_LABELS)) {
    if (prev[key] !== cur[key]) scalars.push({ key, label, from: prev[key], to: cur[key] });
  }
  scalars.sort((a, b) => (a.label < b.label ? -1 : a.label > b.label ? 1 : 0));
  const mapDiff = (name: "ignition" | "afr"): [number, number] => {
    let count = 0;
    let maxDelta = 0;
    for (let r = 0; r < Ecu.LOAD_POINTS; r++) {
      for (let c = 0; c < Ecu.RPM_POINTS; c++) {
        const d = current[name][r][c] - previous[name][r][c];
        if (Math.abs(d) > 1e-6) {
          count += 1;
          if (Math.abs(d) > Math.abs(maxDelta)) maxDelta = d;
        }
      }
    }
    return [count, maxDelta];
  };
  const [ignCount, ignMax] = mapDiff("ignition");
  const [afrCount, afrMax] = mapDiff("afr");
  let boostCount = 0;
  let fuelCount = 0;
  for (let c = 0; c < Ecu.RPM_POINTS; c++) {
    if (current.boost[c] !== previous.boost[c]) boostCount += 1;
    if (current.dieselFuel[c] !== previous.dieselFuel[c]) fuelCount += 1;
  }
  return {
    scalars,
    ignitionCells: ignCount,
    ignitionMaxDelta: ignMax,
    afrCells: afrCount,
    afrMaxDelta: afrMax,
    boostCells: boostCount,
    dieselFuelCells: fuelCount,
    changed: scalars.length + ignCount + afrCount + boostCount + fuelCount,
  };
}
