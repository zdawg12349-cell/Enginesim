// Port fidelity: the TypeScript simulation must compute the same results as
// the original Luau implementation. The golden files were produced by
// tests/tools/export_web_golden.luau, run with Lune against that original
// (both are in the git history up to commit 8ce85e5).
import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { ENGINES, ENGINE_BY_ID } from "../src/data/engines";
import { PARTS, priceFor } from "../src/data/parts";
import { SLOTS } from "../src/data/slots";
import * as Progression from "../src/data/progression";
import { derive } from "../src/sim/buildModel";
import * as Compatibility from "../src/sim/compatibility";
import * as Ecu from "../src/sim/ecu";
import { EngineSimulation } from "../src/sim/engineSimulation";
import * as Dyno from "../src/sim/dyno";
import * as TuneAdvisor from "../src/sim/tuneAdvisor";

// eslint-disable-next-line @typescript-eslint/no-explicit-any
function golden(name: string): any {
  return JSON.parse(readFileSync(join(__dirname, "golden", name + ".json"), "utf8"));
}

/** Empty Luau tables arrive as {} in JSON; treat them as empty lists. */
function arr<T>(x: unknown): T[] {
  return Array.isArray(x) ? (x as T[]) : [];
}

function close(actual: number, expected: number, rel: number, abs = 1e-9): boolean {
  return Math.abs(actual - expected) <= Math.max(abs, rel * Math.abs(expected));
}

function expectClose(actual: number, expected: number, rel: number, label: string, abs = 1e-9): void {
  if (!close(actual, expected, rel, abs)) {
    throw new Error(`${label}: expected ${expected}, got ${actual}`);
  }
}

describe("port fidelity: build model", () => {
  const specs = golden("specs");
  for (const engine of ENGINES) {
    it(`derives the same stock spec for ${engine.id}`, () => {
      const g = specs[engine.id];
      const spec = derive(engine.id, engine.stock) as unknown as Record<string, unknown>;
      for (const [key, value] of Object.entries(g)) {
        if (typeof value === "number") expectClose(spec[key] as number, value, 1e-12, key);
        else if (typeof value === "boolean" || typeof value === "string") expect(spec[key], key).toBe(value);
      }
      expect([...(spec.blockers as string[])].sort()).toEqual([...arr<string>(g.blockers)].sort());
      expect(spec.warnings).toEqual(arr(g.warnings));
      const sound = spec.sound as Record<string, unknown>;
      for (const [key, value] of Object.entries(g.sound)) {
        if (typeof value === "number") expectClose(sound[key] as number, value, 1e-12, "sound." + key);
        else if (Array.isArray(value) || (typeof value === "object" && value !== null)) expect(sound[key]).toEqual(arr(value));
        else expect(sound[key], "sound." + key).toBe(value);
      }
      expect(spec.intercooler).toEqual(g.intercooler);
      expect(spec.wastegate).toEqual(g.wastegate);
      expect(spec.bov).toEqual(g.bov);
      if (g.variableCam) expect(spec.variableCam).toEqual(g.variableCam);
      else expect(spec.variableCam).toBeUndefined();
    });
  }
});

describe("port fidelity: ECU default calibration", () => {
  const tunes = golden("tunes");
  it("produces identical default tunes for all 17 engines", () => {
    for (const engine of ENGINES) {
      const t = Ecu.defaultTune(engine.id);
      const g = tunes[engine.id];
      for (const key of Object.keys(g)) {
        const a = (t as unknown as Record<string, unknown>)[key];
        if (typeof g[key] === "number") expectClose(a as number, g[key], 1e-12, engine.id + "." + key);
        else expect(a, engine.id + "." + key).toEqual(g[key]);
      }
    }
  });
});

describe("port fidelity: compatibility", () => {
  const compat = golden("compat");
  for (const engine of ENGINES) {
    it(`gives identical install/remove verdicts and reasons for ${engine.id}`, () => {
      const g = compat[engine.id];
      const bare = { Block: engine.stock.Block };
      for (const part of PARTS) {
        const [ok, reason] = Compatibility.checkInstall(engine, engine.stock, part.slot, part.id);
        expect([ok, reason ?? ""], "install " + part.id).toEqual(g.install[part.id]);
        const [ok2, reason2] = Compatibility.checkInstall(engine, bare, part.slot, part.id);
        expect([ok2, reason2 ?? ""], "bare install " + part.id).toEqual(g.installBare[part.id]);
      }
      for (const slot of SLOTS) {
        const [ok, reason] = Compatibility.checkRemove(engine, engine.stock, slot.key);
        expect([ok, reason ?? ""], "remove " + slot.key).toEqual(g.remove[slot.key]);
        const [st, why] = Compatibility.slotStatus(engine, engine.stock, slot.key);
        expect([st, why ?? ""], "status " + slot.key).toEqual(g.status[slot.key]);
        const [st2, why2] = Compatibility.slotStatus(engine, bare, slot.key);
        expect([st2, why2 ?? ""], "bare status " + slot.key).toEqual(g.statusBare[slot.key]);
        const ids = Compatibility.optionsFor(engine, slot.key).map((p) => p.id);
        expect(ids, "options " + slot.key).toEqual(arr(g.options[slot.key]));
      }
      expect(Compatibility.progress(engine, bare)).toEqual(g.progressBare);
    });
  }
});

describe("port fidelity: scenarios", () => {
  const scenarios = golden("scenarios");
  const dynos = golden("dynos");
  const advisor = golden("advisor");
  const traces = golden("traces");

  for (const sc of scenarios) {
    it(`matches the tune advice for ${sc.name}`, () => {
      const spec = derive(sc.engine, sc.installed);
      const tune = Ecu.sanitize(sc.engine, sc.tune);
      const findings = TuneAdvisor.analyze(spec, tune);
      const expected = arr<Record<string, unknown>>(advisor[sc.name]).map((f: Record<string, unknown>) => ({
        level: f.level,
        code: f.code,
        text: f.text,
        cells: f.cells ? (f.cells as number[][]).map(([r, c]) => [r - 1, c - 1]) : undefined,
        map: f.map,
      }));
      expect(findings.map((f) => ({ ...f }))).toEqual(expected);
    });

    it(`matches the dyno result for ${sc.name}`, () => {
      const g = dynos[sc.name];
      const spec = derive(sc.engine, sc.installed);
      const tune = Ecu.sanitize(sc.engine, sc.tune);
      const sim = new EngineSimulation(spec, tune, { authoritative: true });
      const run = Dyno.create(sim);
      let guard = 0;
      while (run.phase !== "Done" && run.phase !== "Aborted" && guard < 12000) {
        Dyno.update(run, 1 / 60);
        guard++;
      }
      const r = run.result!;
      expect(r.valid).toBe(g.valid);
      expect(r.invalidReason ?? "").toBe(g.invalidReason);
      expect(r.samples.length).toBe(g.sampleCount);
      const rel = 1e-6;
      expectClose(r.peakHp, g.peakHp, rel, "peakHp");
      expectClose(r.peakTorque, g.peakTorque, rel, "peakTorque");
      expectClose(r.peakHpRpm, g.peakHpRpm, rel, "peakHpRpm");
      expectClose(r.peakTorqueRpm, g.peakTorqueRpm, rel, "peakTorqueRpm");
      expectClose(r.maxBoost, g.maxBoost, rel, "maxBoost", 1e-6);
      expectClose(r.maxEgt, g.maxEgt, rel, "maxEgt");
      expectClose(r.duration, g.duration, 1e-9, "duration");
      g.samples.forEach((s: Record<string, number>, k: number) => {
        const mine = r.samples[k * 8];
        expectClose(mine.rpm, s.rpm, rel, `sample ${k} rpm`);
        expectClose(mine.torque, s.torque, rel, `sample ${k} torque`, 1e-6);
      });
      for (const [key, value] of Object.entries(g.health as Record<string, number>))
        expectClose(sim.health[key], value, 1e-6, "health " + key, 1e-6);
    });

    it(`matches the transient trace for ${sc.name}`, () => {
      const g = traces[sc.name];
      const spec = derive(sc.engine, sc.installed);
      const tune = Ecu.sanitize(sc.engine, sc.tune);
      const sim = new EngineSimulation(spec, tune, { authoritative: true });
      sim.start();
      const events: string[] = [];
      const dt = 1 / 60;
      let k = 0;
      for (let frame = 1; frame <= 60 * 14; frame++) {
        const time = frame * dt;
        let throttle = 0;
        let launch = false;
        if (time > 4 && time < 6) throttle = 1;
        else if (time > 6 && time < 9) throttle = 0.4;
        else if (time > 10 && time < 12) {
          throttle = 1;
          launch = true;
        }
        sim.update(dt, { throttle, launch });
        if (frame % 15 === 0) {
          const e = g.trace[k++];
          const s = sim.s;
          expect(s.running, `running @${time}`).toBe(e.running);
          expectClose(s.rpm, e.rpm, 1e-6, `rpm @${time.toFixed(2)}`, 1e-6);
          expectClose(s.boost, e.boost, 1e-6, `boost @${time.toFixed(2)}`, 1e-6);
          expectClose(s.egt, e.egt, 1e-6, `egt @${time.toFixed(2)}`, 1e-6);
          expectClose(s.turboSpeed, e.turboSpeed, 1e-6, `turbo @${time.toFixed(2)}`, 1e-6);
        }
        for (const ev of sim.drainEvents()) events.push(ev.t);
      }
      expect(events).toEqual(arr(g.events));
      expect(sim.activeWarnings()).toEqual(arr(g.warnings));
    });
  }
});

describe("port fidelity: deterministic failure", () => {
  it("destroys the valvetrain at the same moment with the same explanation", () => {
    const g = golden("failure");
    const engine = ENGINE_BY_ID.i4_na_20;
    const installed = { ...engine.stock, ECU: "ecu_race" };
    const spec = derive("i4_na_20", installed);
    const tune = Ecu.sanitize("i4_na_20", { ...Ecu.defaultTune("i4_na_20"), revLimit: 9500 });
    const sim = new EngineSimulation(spec, tune, { authoritative: true });
    sim.start();
    let failedAt = -1;
    for (let frame = 1; frame <= 3600; frame++) {
      sim.update(1 / 60, { throttle: frame > 180 ? 1 : 0 });
      if (sim.s.failed) {
        failedAt = frame / 60;
        break;
      }
    }
    expectClose(failedAt, g.failedAt, 1e-9, "failedAt");
    expect(sim.s.failedComponent).toBe(g.component);
    expect(sim.s.failure).toBe(g.message);
    for (const [key, value] of Object.entries(g.health as Record<string, number>))
      expectClose(sim.health[key], value, 1e-6, "health " + key, 1e-6);
  });
});

describe("port fidelity: progression", () => {
  const g = golden("progression");
  it("picks the same daily challenges (bit-exact RNG)", () => {
    for (const [day, ids] of Object.entries(g.challenges)) {
      expect(Progression.dailyChallenges(Number(day)).map((c) => c.id)).toEqual(ids);
    }
  });
  it("computes the same rewards, repair, rebuild and part prices", () => {
    for (const [hp, values] of Object.entries(g.rewards as Record<string, number[]>)) {
      const h = Number(hp);
      expect([
        Progression.dynoReward(h, 12, 0),
        Progression.dynoReward(h, 0, 2),
        Progression.offlineEarnings(h, 3 * 3600),
        Progression.offlineEarnings(h, 20 * 3600),
      ]).toEqual(values);
    }
    for (const engine of ENGINES) {
      const [total, breakdown] = Progression.repairCost(engine, engine.stock, {
        Block: 100,
        Pistons: 40,
        Turbo: 0,
        HeadGasket: 75,
      });
      expect(total).toBe(g.repair[engine.id].total);
      expect(breakdown).toEqual(g.repair[engine.id].breakdown);
      expect(Progression.rebuildCost(engine, engine.stock, 37)).toBe(g.rebuild[engine.id]);
      for (const part of PARTS) expect(priceFor(part, engine), part.id).toBe(g.price[engine.id][part.id]);
    }
  });
});
