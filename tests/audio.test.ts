// Sound synthesis and the engine sound mix (the mix tests are ported from the
// original audio suite).

import { describe, expect, it } from "vitest";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { ENGINES, getEngine } from "../src/data/engines";
import { derive } from "../src/sim/buildModel";
import { biquad, dft, irfft, lfilter, periodicChain, periodicNoise, rms, Rng, comb } from "../src/audio/dsp";
import * as Mix from "../src/audio/mix";
import { noteSound } from "../src/audio/audioController";
import { buildKey } from "../src/audio/engineAudio";
import { effectJobs, engineJobs, EngineVoice, groupJobs, loopFrames, renderExhaust, ENGINE_SR, UI_SOUNDS } from "../src/audio/synth";
import { catalogue, regionInfo, voiceData } from "../src/audio/voices";

function stock(engineId: string, overrides: Record<string, string | false> = {}): Record<string, string> {
  const out: Record<string, string> = { ...getEngine(engineId)!.stock };
  for (const [slot, part] of Object.entries(overrides)) {
    if (part === false) delete out[slot];
    else out[slot] = part;
  }
  return out;
}

function profileFor(engineId: string, overrides: Record<string, string | false> = {}) {
  const spec = derive(engineId, stock(engineId, overrides));
  return { profile: Mix.profile(getEngine(engineId), spec, regionInfo)!, spec };
}

function telemetry(fields: Record<string, unknown>): Mix.MixTelemetry {
  return { rpm: 0, throttle: 0, loadFraction: 0, running: false, cranking: false, coolant: 85, fan: 0, ...fields };
}

const COMBUSTION = ["idle", "on_low", "on_mid", "on_high", "off_low", "off_mid", "off_high", "hc_low", "hc_mid", "hc_high"] as const;

function combustionVolume(mix: Mix.Mix): number {
  return Math.sqrt(COMBUSTION.reduce((s, name) => s + mix.layers[name].volume ** 2, 0));
}

function db(ratio: number): number {
  return 20 * Math.log10(ratio);
}

function seq(values: number[]): () => number {
  let i = -1;
  return () => {
    i = (i + 1) % values.length;
    return values[i];
  };
}

// ---------------------------------------------------------------------------
// DSP
// ---------------------------------------------------------------------------

describe("dsp", () => {
  it("the FFT matches a direct DFT for power-of-two and other lengths", () => {
    for (const n of [8, 12, 31, 100]) {
      const rng = new Rng("fft", n);
      const re = Float64Array.from({ length: n }, () => rng.normal());
      const im = Float64Array.from({ length: n }, () => rng.normal());
      const fr = Float64Array.from(re);
      const fi = Float64Array.from(im);
      dft(fr, fi);
      for (let k = 0; k < n; k++) {
        let sr = 0;
        let si = 0;
        for (let t = 0; t < n; t++) {
          const a = (-2 * Math.PI * k * t) / n;
          sr += re[t] * Math.cos(a) - im[t] * Math.sin(a);
          si += re[t] * Math.sin(a) + im[t] * Math.cos(a);
        }
        expect(Math.abs(fr[k] - sr)).toBeLessThan(1e-8 * n);
        expect(Math.abs(fi[k] - si)).toBeLessThan(1e-8 * n);
      }
      // Round trip.
      dft(fr, fi, true);
      for (let t = 0; t < n; t++) expect(Math.abs(fr[t] / n - re[t])).toBeLessThan(1e-9);
    }
    // irfft of a single bin is a cosine.
    const n = 30;
    const sre = new Float64Array(16);
    const sim = new Float64Array(16);
    sre[3] = n / 2;
    const x = irfft(sre, sim, n);
    for (let t = 0; t < n; t++) expect(x[t]).toBeCloseTo(Math.cos((2 * Math.PI * 3 * t) / n), 9);
  });

  it("periodic noise is band limited, unit level and deterministic", () => {
    const sr = 32000;
    const n = 6400;
    const a = periodicNoise(n, new Rng("noise"), 500, 4000, sr);
    const b = periodicNoise(n, new Rng("noise"), 500, 4000, sr);
    expect(Array.from(a)).toEqual(Array.from(b));
    expect(rms(a)).toBeCloseTo(1, 6);
    const re = Float64Array.from(a);
    const im = new Float64Array(n);
    dft(re, im);
    let inside = 0;
    let outside = 0;
    for (let k = 1; k < n / 2; k++) {
      const f = (k * sr) / n;
      const p = re[k] ** 2 + im[k] ** 2;
      if (f >= 500 && f <= 4000) inside += p;
      else outside += p;
    }
    expect(outside / inside).toBeLessThan(1e-12);
  });

  it("filters behave like their textbook responses", () => {
    const sr = 32000;
    const tone = (f: number) => Float64Array.from({ length: 3200 }, (_, i) => Math.sin((2 * Math.PI * f * i) / sr));
    const lp = (f: number) => rms(periodicChain(tone(f), [biquad("lp", 1000, Math.SQRT1_2, sr)], 4));
    expect(lp(100) / rms(tone(100))).toBeCloseTo(1, 2);
    expect(lp(1000) / rms(tone(1000))).toBeCloseTo(Math.SQRT1_2, 2);
    expect(lp(8000) / rms(tone(8000))).toBeLessThan(0.03);
    const peak = rms(periodicChain(tone(500), [biquad("peak", 500, 1, sr, 6)], 4)) / rms(tone(500));
    expect(db(peak)).toBeCloseTo(6, 1);
    // A comb resonates at multiples of 1 / delay.
    const impulse = new Float64Array(400);
    impulse[0] = 1;
    const y = lfilter(impulse, [comb(100 / sr, 0.5, 0, sr)]);
    expect(y[0]).toBe(1);
    expect(y[100]).toBeCloseTo(0.5, 12);
    expect(y[200]).toBeCloseTo(0.25, 12);
  });

  it("steady-state filtering makes loops seamless", () => {
    const sr = 8000;
    const x = Float64Array.from({ length: 800 }, (_, i) => (i % 97 === 0 ? 1 : 0) + Math.sin(i));
    const filters = [comb(0.004, 0.55, 0.35, sr), biquad("lp", 900, 0.6, sr), biquad("hp", 40, 0.7, sr)];
    const a = periodicChain(x, filters, 8);
    const b = periodicChain(x, filters, 9);
    let diff = 0;
    for (let i = 0; i < a.length; i++) diff = Math.max(diff, Math.abs(a[i] - b[i]));
    expect(diff).toBeLessThan(1e-9);
  });
});

// ---------------------------------------------------------------------------
// Synthesis
// ---------------------------------------------------------------------------

describe("synthesis", () => {
  it("engine voices come from the game data and match the original export", () => {
    const golden = JSON.parse(readFileSync(join(__dirname, "golden", "audio_engines.json"), "utf8"));
    expect(golden.length).toBe(17);
    for (const g of golden) {
      const d = voiceData(g.id)!;
      expect(d).toBeDefined();
      const cylinders = Array.isArray(g.cylinderData) ? g.cylinderData : [];
      expect(d.cylinders.length).toBe(cylinders.length);
      cylinders.forEach((c: { fire: number; bank: number }, i: number) => {
        expect(d.cylinders[i].fire).toBeCloseTo(c.fire, 6);
        expect(d.cylinders[i].bank).toBe(c.bank);
      });
      const rotors = Array.isArray(g.rotors) ? g.rotors.map((r: { phase: number }) => r.phase) : [];
      expect(d.rotors.length).toBe(rotors.length);
      rotors.forEach((p: number, i: number) => expect(d.rotors[i]).toBeCloseTo(p, 6));
      expect(d.turboConfig).toBe(g.turboConfig);
      expect([d.idleRpm, d.redline, d.limiter]).toEqual([g.idleRpm, g.redline, g.limiter]);
      expect(d.family).toBe(g.sound.family);
      expect(d.timingDrive).toBe(g.timingDrive);
      expect(d.valvesPerCylinder).toBe(g.valvesPerCylinder);
    }
  });

  it("loops are whole engine cycles at the RPM they report", () => {
    for (const engine of ENGINES) {
      const voice = new EngineVoice(voiceData(engine.id)!);
      for (const rpm of [engine.idleRpm, engine.redline * 0.6]) {
        const [cycles, n, exact] = loopFrames(voice, rpm, 1, ENGINE_SR);
        expect(cycles).toBeGreaterThanOrEqual(1);
        expect(Math.abs(exact - rpm) / rpm).toBeLessThan(0.01);
        // n samples hold exactly `cycles` engine cycles at the exact RPM.
        expect(cycles * voice.cycleTime(exact) * ENGINE_SR).toBeCloseTo(n, 6);
      }
    }
  });

  it("renders finite, levelled loops and one-shots", () => {
    for (const id of ["i4_na_20", "r2_13", "dv8_67", "b4_25"]) {
      const jobs = engineJobs(voiceData(id)!);
      for (const job of jobs) {
        const x = job.render();
        expect(x.length).toBeGreaterThan(1000);
        for (const v of x) expect(Number.isFinite(v)).toBe(true);
        expect(Math.abs(db(rms(x)) + 20)).toBeLessThan(2.5);
        expect(Math.max(...Array.from(x, Math.abs))).toBeLessThanOrEqual(10 ** (-1.5 / 20) + 1e-6);
      }
    }
    const fx = effectJobs();
    for (const job of fx) {
      const x = job.render();
      for (const v of x) expect(Number.isFinite(v)).toBe(true);
      if (!job.info.loop) expect(Math.max(...Array.from(x, Math.abs))).toBeCloseTo(10 ** (-3 / 20), 3);
    }
  }, 60000);

  it("engines sound different from each other and from their own variants", () => {
    const spectrum = (x: Float32Array): number[] => {
      // Energy in octave bands (a coarse timbre fingerprint).
      const n = 8192;
      const re = Float64Array.from(x.subarray(0, n));
      const im = new Float64Array(n);
      dft(re, im);
      const bands = [0, 0, 0, 0, 0, 0, 0, 0];
      for (let k = 1; k < n / 2; k++) {
        const f = (k * ENGINE_SR) / n;
        const band = Math.min(7, Math.max(0, Math.floor(Math.log2(f / 60))));
        bands[band] += re[k] ** 2 + im[k] ** 2;
      }
      const total = bands.reduce((a, b) => a + b, 0);
      return bands.map((b) => b / total);
    };
    const midLoop = (id: string, key = "on_mid") => {
      const job = engineJobs(voiceData(id)!).find((j) => j.info.key === `${id}.${key}`)!;
      return spectrum(job.render());
    };
    const distance = (a: number[], b: number[]) => Math.sqrt(a.reduce((s, v, i) => s + (v - b[i]) ** 2, 0));
    const i4 = midLoop("i4_na_20");
    const d6 = midLoop("d6_30");
    const r2 = midLoop("r2_13");
    expect(distance(i4, d6)).toBeGreaterThan(0.03);
    expect(distance(i4, r2)).toBeGreaterThan(0.03);
    // Same engine, same render: identical (deterministic synthesis).
    expect(distance(i4, midLoop("i4_na_20"))).toBe(0);
    // The equal-length boxer is its own recording.
    const ul = engineJobs(voiceData("b4_25")!).find((j) => j.info.key === "b4_25.on_mid")!.render();
    const el = engineJobs(voiceData("b4_25")!).find((j) => j.info.key === "b4_25.EL.on_mid")!.render();
    expect(ul.length === el.length && ul.every((v, i) => v === el[i])).toBe(false);
  }, 60000);

  it("a cut loop at the limiter is quieter between bounces", () => {
    const voice = new EngineVoice(voiceData("i4_na_20")!);
    const [free] = renderExhaust(voice, 7200, 1, 0.5, ENGINE_SR, "test");
    const [cut] = renderExhaust(voice, 7200, 1, 0.5, ENGINE_SR, "test", () => true);
    expect(rms(cut)).toBeLessThan(rms(free) * 0.3);
  });

  it("the catalogue lists every region with its render group", () => {
    const cat = catalogue();
    for (const engine of ENGINES) {
      for (const layer of ["idle", "on_low", "on_mid", "on_high", "off_low", "off_mid", "off_high", "limiter", "intake", "mech", "crank"]) {
        const info = cat.get(`${engine.id}.${layer}`);
        expect(info, `${engine.id}.${layer}`).toBeDefined();
        expect(info!.loop).toBe(true);
        expect(info!.rpm).toBeGreaterThan(0);
      }
    }
    for (const kind of UI_SOUNDS) expect(cat.get("ui_" + kind)?.loop).toBe(false);
    for (const group of new Set([...cat.values()].map((i) => i.group))) {
      if (group === "fx") continue;
      const jobs = groupJobs(group, voiceData(group.split(":")[0]));
      expect(jobs.length).toBeGreaterThan(0);
      for (const job of jobs) expect(cat.get(job.info.key)).toEqual(job.info);
    }
    expect(groupJobs("i4_na_20:base", voiceData("d6_30"))).toEqual([]);
  });
});

// ---------------------------------------------------------------------------
// Mix (ported from the original audio suite)
// ---------------------------------------------------------------------------

describe("engine sound mix", () => {
  it("every engine has a complete and distinct sound profile", () => {
    for (const engine of ENGINES) {
      const { profile } = profileFor(engine.id);
      expect(profile).toBeDefined();
      expect(Mix.missingRegions(profile, regionInfo)).toEqual([]);
      for (const layer of ["idle", "on_low", "on_mid", "on_high", "off_low", "off_mid", "off_high", "limiter", "intake", "mech", "crank"] as const) {
        const key = profile.regions[layer];
        expect(key?.startsWith(engine.id + "."), `${engine.id} ${layer}`).toBe(true);
      }
      expect(profile.points.length).toBe(4);
      for (let i = 1; i < 4; i++) expect(profile.points[i].rpm).toBeGreaterThan(profile.points[i - 1].rpm);
      expect(Math.abs(profile.points[0].rpm - engine.idleRpm)).toBeLessThan(1);
      expect(profile.points[3].rpm).toBeLessThan(engine.redline + 1);
    }
    expect(ENGINES.length).toBe(17);
    expect(profileFor("i4_na_20").profile.turbos.length).toBe(0);
    expect(profileFor("v6_tt_35").profile.turbos.length).toBe(2);
    expect(profileFor("d6_30").profile.diesel).toBe(true);
    expect(profileFor("v12_shogun").profile.diesel).toBe(false);
  });

  it("an equal-length boxer header switches to the even-firing loops", () => {
    expect(profileFor("b4_25").profile.regions.on_mid).toBe("b4_25.on_mid");
    const { profile, spec } = profileFor("b4_25", { ExhaustManifold: "exman_turbo_tubular" });
    expect(spec.equalLength).toBe(true);
    expect(profile.regions.on_mid).toBe("b4_25.EL.on_mid");
    expect(profile.regions.idle).toBe("b4_25.EL.idle");
    expect(Mix.missingRegions(profile, regionInfo)).toEqual([]);
    expect(Mix.groupsFor(profile, regionInfo).sort()).toEqual(["b4_25:EL", "b4_25:aux", "fx"]);
  });

  it("the muffler changes level and tone, and removing it is much louder", () => {
    const touring = profileFor("i4_na_20", { Muffler: "muffler_touring" }).profile;
    const stockP = profileFor("i4_na_20", { Muffler: "muffler_stock" }).profile;
    const perf = profileFor("i4_na_20", { Muffler: "muffler_perf" }).profile;
    const straight = profileFor("i4_na_20", { Muffler: "muffler_straight" }).profile;
    const del = profileFor("i4_na_20", { Muffler: "muffler_delete" }).profile;
    const none = profileFor("i4_na_20", { Muffler: false }).profile;
    expect(touring.exhaustGain).toBeLessThan(stockP.exhaustGain);
    expect(stockP.exhaustGain).toBeLessThan(perf.exhaustGain);
    expect(perf.exhaustGain).toBeLessThan(straight.exhaustGain);
    expect(db(del.exhaustGain / stockP.exhaustGain)).toBeGreaterThan(10);
    expect(none.exhaustGain).toBeCloseTo(del.exhaustGain, 6);
    const t = telemetry({ rpm: 5000, throttle: 1, loadFraction: 0.8, running: true });
    const mix = Mix.newMix();
    Mix.compute(stockP, t, { camHigh: false }, mix);
    expect(mix.exhaustOpen).toBe(false);
    const stockCut = mix.exhaustCutoff;
    expect(stockCut).toBeLessThan(4000);
    Mix.compute(touring, t, { camHigh: false }, mix);
    expect(mix.exhaustCutoff).toBeLessThan(stockCut);
    Mix.compute(straight, t, { camHigh: false }, mix);
    expect(mix.exhaustCutoff).toBeGreaterThan(stockCut);
    Mix.compute(del, t, { camHigh: false }, mix);
    expect(mix.exhaustOpen).toBe(true);
    expect(mix.exhaustGain).toBeCloseTo(del.exhaustGain, 9);
    expect(del.popGain).toBeGreaterThan(stockP.popGain);
  });

  it("the cutoff opens with flow and load", () => {
    const { profile } = profileFor("i4_na_20");
    const mix = Mix.newMix();
    Mix.compute(profile, telemetry({ rpm: 900, loadFraction: 0.1, running: true }), { camHigh: false }, mix);
    const idleCut = mix.exhaustCutoff;
    Mix.compute(profile, telemetry({ rpm: 6500, throttle: 1, loadFraction: 0.9, running: true }), { camHigh: false }, mix);
    expect(mix.exhaustCutoff).toBeGreaterThan(idleCut * 1.4);
  });

  it("RPM cross-fades keep constant power and follow the engine speed", () => {
    const { profile } = profileFor("i6_na_30");
    let last = 0;
    for (let rpm = 0; rpm <= 9000; rpm += 37) {
      const w = Mix.pointWeights(profile.points, rpm);
      let power = 0;
      let position = 0;
      w.forEach((v, i) => {
        expect(v).toBeGreaterThanOrEqual(0);
        expect(v).toBeLessThanOrEqual(1);
        power += v * v;
        position += (i + 1) * v * v;
      });
      expect(power).toBeCloseTo(1, 9);
      expect(position).toBeGreaterThanOrEqual(last - 1e-9);
      last = position;
    }
    const mix = Mix.newMix();
    const midRpm = profile.points[2].rpm;
    Mix.compute(profile, telemetry({ rpm: midRpm, throttle: 1, loadFraction: 0.8, running: true }), { camHigh: false }, mix);
    expect(mix.layers.on_mid.speed).toBeCloseTo(1, 6);
    expect(mix.layers.on_mid.volume).toBeCloseTo(0.6 + (0.4 * midRpm) / profile.redline, 6);
    let previous = 0;
    for (let rpm = profile.points[1].rpm; rpm <= profile.points[3].rpm; rpm += 250) {
      Mix.compute(profile, telemetry({ rpm, throttle: 1, loadFraction: 0.8, running: true }), { camHigh: false }, mix);
      expect(mix.layers.on_mid.speed).toBeGreaterThan(previous);
      previous = mix.layers.on_mid.speed;
    }
  });

  it("load moves the mix between full-load and overrun loops", () => {
    const { profile } = profileFor("v10_na_52");
    const rpm = profile.points[2].rpm;
    const mix = Mix.newMix();
    Mix.compute(profile, telemetry({ rpm, throttle: 1, loadFraction: 0.8, running: true }), { camHigh: false }, mix);
    expect(mix.layers.on_mid.volume).toBeGreaterThan(0.5);
    expect(mix.layers.off_mid.volume).toBeLessThan(1e-6);
    const onIntake = mix.layers.intake.volume;
    Mix.compute(profile, telemetry({ rpm, throttle: 0, loadFraction: 0, running: true }), { camHigh: false }, mix);
    expect(mix.layers.on_mid.volume).toBeLessThan(1e-6);
    expect(mix.layers.off_mid.volume).toBeGreaterThan(0.2);
    expect(mix.layers.intake.volume).toBeLessThan(onIntake * 0.3);
    Mix.compute(profile, telemetry({ rpm, throttle: 0.5, loadFraction: 0.4, running: true }), { camHigh: false }, mix);
    const on = mix.layers.on_mid.volume;
    const off = mix.layers.off_mid.volume / 0.42;
    expect(on * on + off * off).toBeCloseTo((0.6 + (0.4 * rpm) / profile.redline) ** 2, 6);
  });

  it("the rev limiter cross-fades to the cut loop", () => {
    const { profile } = profileFor("i4_na_20");
    const mix = Mix.newMix();
    const rpm = getEngine("i4_na_20")!.redline;
    Mix.compute(profile, telemetry({ rpm, throttle: 1, loadFraction: 0.8, running: true }), { camHigh: false }, mix);
    const free = combustionVolume(mix);
    expect(mix.layers.limiter.volume).toBe(0);
    Mix.compute(profile, telemetry({ rpm, throttle: 1, loadFraction: 0.8, running: true, limiter: true }), { camHigh: false }, mix);
    expect(mix.layers.limiter.volume).toBeGreaterThan(0.9);
    expect(combustionVolume(mix)).toBeLessThan(free * 0.3);
    Mix.compute(profile, telemetry({ rpm, throttle: 1, loadFraction: 0.8, running: true, cutFraction: 0.3 }), { camHigh: false }, mix);
    expect(mix.layers.limiter.volume).toBeGreaterThan(0);
    expect(mix.layers.limiter.volume).toBeLessThan(0.9);
  });

  it("the high-rev engine switches to its high-lift cam loops", () => {
    const { profile } = profileFor("i4_hr_20");
    expect(profile.hasHighCam).toBe(true);
    expect(profileFor("i4_na_20").profile.hasHighCam).toBe(false);
    const mix = Mix.newMix();
    const t = telemetry({ rpm: profile.points[2].rpm, throttle: 1, loadFraction: 0.8, running: true });
    Mix.compute(profile, t, { camHigh: false }, mix);
    expect(mix.layers.on_mid.volume).toBeGreaterThan(0.5);
    expect(mix.layers.hc_mid.volume).toBe(0);
    Mix.compute(profile, t, { camHigh: true }, mix);
    expect(mix.layers.on_mid.volume).toBe(0);
    expect(mix.layers.hc_mid.volume).toBeGreaterThan(0.5);
    expect(mix.layers.hc_mid.speed).toBeCloseTo((t.rpm as number) / (profile.refRpm.hc_mid as number), 6);
    Mix.compute(profileFor("i4_na_20").profile, t, { camHigh: true }, mix);
    expect(mix.layers.on_mid.volume).toBeGreaterThan(0.1);
  });

  it("a stopped engine is silent; cranking plays the starter only", () => {
    const { profile } = profileFor("d6_30");
    const mix = Mix.newMix();
    Mix.compute(profile, telemetry({ turbos: [0] }), { camHigh: false }, mix);
    for (const name of Mix.LAYERS) expect(mix.layers[name].volume, name).toBe(0);
    Mix.compute(profile, telemetry({ rpm: 200, cranking: true }), { camHigh: false }, mix);
    expect(mix.layers.crank.volume).toBeGreaterThan(0.5);
    expect(mix.layers.mech.volume).toBeGreaterThan(0);
    expect(combustionVolume(mix)).toBe(0);
    expect(mix.layers.intake.volume).toBe(0);
  });

  it("turbo layers follow the real shaft speed and exist only with a turbo", () => {
    const mix = Mix.newMix();
    Mix.compute(
      profileFor("i4_na_20").profile,
      telemetry({ rpm: 5000, throttle: 1, loadFraction: 0.8, running: true, turbos: [0.9], map: 200 }),
      { camHigh: false },
      mix,
    );
    for (const name of ["turbo1", "turbo2", "hiss", "surge", "wastegate"] as const) expect(mix.layers[name].volume).toBe(0);
    const turbo = profileFor("i4_t_20").profile;
    let lastVolume = -1;
    let lastSpeed = 0;
    for (const speed of [0.1, 0.3, 0.5, 0.7, 0.9]) {
      Mix.compute(
        turbo,
        telemetry({ rpm: 5000, throttle: 1, loadFraction: 0.8, running: true, turbos: [speed], map: 101.325 + 100 * speed }),
        { camHigh: false },
        mix,
      );
      expect(mix.layers.turbo1.volume).toBeGreaterThan(lastVolume);
      expect(mix.layers.turbo1.speed).toBeGreaterThan(lastSpeed);
      lastVolume = mix.layers.turbo1.volume;
      lastSpeed = mix.layers.turbo1.speed;
    }
    expect(mix.layers.turbo2.volume).toBe(0);
    Mix.compute(
      profileFor("v6_tt_35").profile,
      telemetry({ rpm: 5000, throttle: 1, loadFraction: 0.8, running: true, turbos: [0.7, 0.6] }),
      { camHigh: false },
      mix,
    );
    expect(mix.layers.turbo1.volume).toBeGreaterThan(0);
    expect(mix.layers.turbo2.volume).toBeGreaterThan(0);
    const internal = profileFor("i4_t_20", { Wastegate: "wg_stock" }).profile;
    const vented = profileFor("i4_t_20", { Wastegate: "wg_ext_screamer" }).profile;
    expect(vented.wastegateVented && !internal.wastegateVented).toBe(true);
    const t = telemetry({ rpm: 6000, throttle: 1, loadFraction: 0.9, running: true, turbos: [0.9], wastegate: 0.8, map: 101.325 + 120 });
    Mix.compute(internal, t, { camHigh: false }, mix);
    const quiet = mix.layers.wastegate.volume;
    Mix.compute(vented, t, { camHigh: false }, mix);
    expect(mix.layers.wastegate.volume).toBeGreaterThan(quiet * 3);
    t.surge = 0.6;
    Mix.compute(internal, t, { camHigh: false }, mix);
    expect(mix.layers.surge.volume).toBeGreaterThan(0.5);
  });

  it("events map to existing one-shots on the right emitter", () => {
    const { profile } = profileFor("i4_t_20", { BlowOff: "bov_vented" });
    const random = seq([0.1, 0.6, 0.9, 0.3, 0.999999]);
    for (const kind of ["Pop", "Bang", "Bov", "Knock", "Failure", "Crank", "Glow", "Stop", "Stall", "Cam"]) {
      for (let k = 0; k < 5; k++) {
        const s = Mix.eventSound(profile, { t: kind, i: 0.8 }, random, regionInfo);
        expect(s.region && regionInfo(s.region), kind).toBeTruthy();
        expect(s.volume).toBeGreaterThan(0);
        expect(s.volume).toBeLessThanOrEqual(1.5);
        expect(["exhaust", "block", "bov"]).toContain(s.bus);
      }
    }
    expect(Mix.eventSound(profile, { t: "Bov", i: 1 }, random, regionInfo).region).toBe("bov_Vented");
    for (const [kind, region] of [
      ["Recirculating", "bov_Recirculating"],
      ["Hybrid", "bov_Hybrid"],
      ["Race", "bov_Race"],
    ]) {
      expect(Mix.eventSound(profile, { t: "Bov", kind, i: 1 }, random, regionInfo).region).toBe(region);
    }
    const none = profileFor("i4_t_20", { BlowOff: "bov_none" }).profile;
    expect(none.bovKind).toBe("None");
    expect(Mix.eventSound(none, { t: "Bov", i: 1 }, random, regionInfo).region).toBeUndefined();
    expect(Mix.eventSound(profile, { t: "Pop", i: 1 }, random, regionInfo).bus).toBe("exhaust");
    expect(Mix.eventSound(profile, { t: "Unknown" }, random, regionInfo).region).toBeUndefined();
  });

  it("every volume stays finite and bounded for hostile telemetry", () => {
    const bad = [NaN, Infinity, -Infinity, -5, 1e9];
    const mix = Mix.newMix();
    const rng = new Rng("hostile");
    const pick = (lo: number, hi: number): number => (rng.random() < 0.25 ? bad[Math.floor(rng.random() * bad.length)] : rng.uniform(lo, hi));
    for (const engine of ENGINES) {
      const { profile } = profileFor(engine.id);
      for (let k = 0; k < 25; k++) {
        const t = {
          rpm: pick(0, 12000),
          throttle: pick(0, 1),
          loadFraction: pick(0, 1.6),
          running: rng.random() < 0.8,
          cranking: rng.random() < 0.1,
          limiter: rng.random() < 0.2,
          cutFraction: pick(0, 1),
          turbos: [pick(0, 1.3), pick(0, 1.3)],
          surge: pick(0, 1),
          wastegate: pick(0, 1),
          map: pick(0, 400),
          fan: pick(0, 1),
          coolant: pick(-20, 160),
        };
        Mix.compute(profile, t, { camHigh: rng.random() < 0.5 }, mix);
        for (const name of Mix.LAYERS) {
          const layer = mix.layers[name];
          expect(Number.isFinite(layer.volume)).toBe(true);
          expect(layer.volume).toBeGreaterThanOrEqual(0);
          expect(layer.volume).toBeLessThanOrEqual(1.25);
          expect(layer.speed).toBeGreaterThanOrEqual(0.25);
          expect(layer.speed).toBeLessThanOrEqual(3);
        }
        expect(mix.exhaustCutoff).toBeGreaterThanOrEqual(300);
        expect(mix.exhaustCutoff).toBeLessThanOrEqual(20000);
        expect(mix.exhaustGain).toBeGreaterThanOrEqual(0);
        expect(mix.exhaustGain).toBeLessThanOrEqual(Mix.MAX_EXHAUST_GAIN);
      }
    }
  });
});

describe("audio controller helpers", () => {
  it("volume sliders are sanitised and perceptually scaled", () => {
    const v = Mix.volumes({ master: NaN, engine: 2, exhaust: -1, turbo: 0.5 });
    expect(v).toEqual({ master: 0.8, engine: 1, exhaust: 0, turbo: 0.5, mechanical: 1, ui: 1 });
    expect(Mix.VOLUME_KEYS.length).toBe(6);
    expect(Mix.volumes(undefined).master).toBe(0.8);
    expect(Mix.sliderGain(0)).toBe(0);
    expect(Mix.sliderGain(1)).toBe(1);
    expect(Mix.sliderGain(0.5)).toBeCloseTo(0.25, 9);
    expect(Mix.sliderGain(NaN)).toBe(0);
  });

  it("install animation beats map to tool sounds", () => {
    const random = seq([0.2, 0.7, 0.9999]);
    for (const kind of ["lift", "place", "ratchet", "torque", "loosen", "seat", "remove"]) {
      for (let k = 0; k < 3; k++) {
        const s = Mix.toolSound(kind, random);
        expect(s.region && regionInfo(s.region), kind).toBeTruthy();
        expect(s.volume).toBeGreaterThan(0);
        expect(s.volume).toBeLessThanOrEqual(1);
        expect(s.speed).toBeGreaterThanOrEqual(0.7);
        expect(s.speed).toBeLessThanOrEqual(1.1);
      }
    }
    expect(Mix.toolSound("flash", random).region).toBeUndefined();
    expect(Mix.toolSound("constructor", random).region).toBeUndefined();
  });

  it("notifications pick interface sounds and builds key the profile", () => {
    expect(noteSound("Error")).toBe("error");
    expect(noteSound("Purchase")).toBe("purchase");
    expect(noteSound("Achievement")).toBe("success");
    expect(noteSound("Failure")).toBeUndefined();
    expect(noteSound("Info")).toBe("notify");
    expect(buildKey("i4_na_20", { B: "2", A: "1" })).toBe("i4_na_20:A=1,B=2");
    expect(buildKey(undefined, {})).toBe("");
  });
});
