// The sound of the engine on the stand: positioned emitters (exhaust tip,
// intake, block, turbo, wastegate vent, blow-off valve), one bus per emitter,
// the twenty-one loop layers of the mix and one-shots for pops, bangs,
// blow-off and mechanical events.
//
//   loop source -> layer gain -> bus gain [-> muffler low-pass -> pipe tone
//   (low shelf, mid peak) on the exhaust bus] -> panner -> output
//
// Layers that stay silent for a moment are stopped and restarted at a random
// loop phase when needed, so a quiet engine costs almost nothing.

import { getEngine } from "../data/engines";
import { derive } from "../sim/buildModel";
import { clamp } from "../util/math";
import type { V3 } from "../view/math3d";
import type { SoundBank } from "./bank";
import * as Mix from "./mix";

export const STOP_AFTER = 0.4; // s of silence before a layer stops
export const VOLUME_TAU = 0.035;
export const SPEED_TAU = 0.025;
export const ANCHOR_INTERVAL = 0.1;
/** Fastest playback rate the browser is asked for (sources clamp internally anyway). */
const MAX_RATE = 4;

/** Anchors (engine view anchor names) for each emitter: first found wins. */
export const ANCHORS: Record<Mix.Bus, string[]> = {
  exhaust: ["ExhaustTip1", "PipeEnd", "TurbineOut1", "Collector1"],
  intake: ["IntakeMouth1", "Intake", "Throttle", "ITB1"],
  block: ["Thermostat"],
  turbo: ["Turbo1", "CompIn1"],
  wastegate: ["WastegateVent", "Turbo1"],
  bov: ["Bov", "BovMount", "Throttle"],
};

export interface Placement {
  /** World position of a named anchor of the engine on the stand. */
  anchor(name: string): V3 | undefined;
  /** Engine origin (used when no anchor is found). */
  origin(): V3;
}

interface LayerState {
  gain: GainNode;
  source?: AudioBufferSourceNode;
  volume: number;
  speed: number;
  silent: number;
  region?: string;
}

function ease(current: number, target: number, dt: number, tau: number): number {
  return current + (target - current) * (1 - Math.exp(-dt / tau));
}

function setParam(param: AudioParam, value: number, ctx: BaseAudioContext, tau = 0.015): void {
  if (!Number.isFinite(value)) return;
  param.setTargetAtTime(value, ctx.currentTime, tau);
}

function setPannerPosition(panner: PannerNode, p: V3): void {
  if (panner.positionX) {
    panner.positionX.value = p.x;
    panner.positionY.value = p.y;
    panner.positionZ.value = p.z;
  } else {
    (panner as unknown as { setPosition(x: number, y: number, z: number): void }).setPosition(p.x, p.y, p.z);
  }
}

/** Sound profile key of a build: engine and installed parts. */
export function buildKey(engineId: string | undefined, installed: Record<string, string> | undefined): string {
  if (!engineId || !installed) return "";
  const parts = Object.entries(installed)
    .map(([slot, part]) => slot + "=" + part)
    .sort();
  return engineId + ":" + parts.join(",");
}

export class EngineAudio {
  readonly faders = {} as Record<Mix.Bus, GainNode>;
  readonly panners = {} as Record<Mix.Bus, PannerNode>;
  readonly filter: BiquadFilterNode;
  readonly lowShelf: BiquadFilterNode;
  readonly mid: BiquadFilterNode;
  readonly layers = {} as Record<Mix.LayerName, LayerState>;
  profile?: Mix.Profile;
  profileKey = "";
  readonly mix = Mix.newMix();
  camHigh = false;
  private anchorClock = Infinity;
  active = false;

  constructor(
    private readonly ctx: BaseAudioContext,
    output: AudioNode,
    private readonly bank: SoundBank,
    private readonly placement: Placement,
    private readonly random: () => number = Math.random,
  ) {
    this.filter = ctx.createBiquadFilter();
    this.filter.type = "lowpass";
    this.filter.frequency.value = 16000;
    this.filter.Q.value = 0.707;
    this.lowShelf = ctx.createBiquadFilter();
    this.lowShelf.type = "lowshelf";
    this.lowShelf.frequency.value = 180;
    this.mid = ctx.createBiquadFilter();
    this.mid.type = "peaking";
    this.mid.frequency.value = 500;
    this.mid.Q.value = 0.55;
    for (const bus of Mix.BUSES) {
      const fader = ctx.createGain();
      fader.gain.value = 1;
      const panner = ctx.createPanner();
      panner.panningModel = "equalpower";
      panner.distanceModel = "inverse";
      panner.refDistance = 10;
      panner.rolloffFactor = 0.6;
      panner.maxDistance = 220;
      if (bus === "exhaust") {
        // Muffler: low-pass plus a tone EQ (pipe boom, resonator).
        fader.connect(this.filter);
        this.filter.connect(this.lowShelf);
        this.lowShelf.connect(this.mid);
        this.mid.connect(panner);
      } else {
        fader.connect(panner);
      }
      panner.connect(output);
      this.faders[bus] = fader;
      this.panners[bus] = panner;
    }
    for (const name of Mix.LAYERS) {
      const gain = ctx.createGain();
      gain.gain.value = 0;
      gain.connect(this.faders[Mix.BUS[name]]);
      this.layers[name] = { gain, volume: 0, speed: 1, silent: Infinity };
    }
  }

  /** Rebuilds the sound profile when the build on the stand changed. */
  setBuild(engineId: string | undefined, installed: Record<string, string> | undefined, lookup: Mix.Lookup): void {
    const key = buildKey(engineId, installed);
    if (key === this.profileKey) return;
    this.profileKey = key;
    let profile: Mix.Profile | undefined;
    const engine = engineId ? getEngine(engineId) : undefined;
    if (engine && installed) {
      try {
        profile = Mix.profile(engine, derive(engine.id, installed), lookup);
      } catch {
        profile = undefined;
      }
    }
    this.profile = profile;
    for (const name of Mix.LAYERS) {
      const layer = this.layers[name];
      const region = profile?.regions[name];
      if (region !== layer.region) {
        this.stopLayer(layer);
        layer.region = region;
      }
    }
    this.anchorClock = Infinity;
  }

  private stopLayer(layer: LayerState): void {
    if (layer.source) {
      try {
        layer.source.stop();
      } catch {
        // Already stopped.
      }
      layer.source.disconnect();
      layer.source = undefined;
    }
    layer.volume = 0;
    layer.gain.gain.cancelScheduledValues(this.ctx.currentTime);
    layer.gain.gain.value = 0;
  }

  private startLayer(layer: LayerState, buffer: AudioBuffer, speed: number): void {
    const source = this.ctx.createBufferSource();
    source.buffer = buffer;
    source.loop = true;
    source.playbackRate.value = clamp(speed, 0.05, MAX_RATE);
    source.connect(layer.gain);
    // A random loop phase so layers never phase-lock.
    source.start(this.ctx.currentTime, this.random() * buffer.duration);
    layer.source = source;
  }

  private placeEmitters(): void {
    const origin = this.placement.origin();
    const block = this.placement.anchor("Thermostat") ?? origin;
    for (const bus of Mix.BUSES) {
      let position = block;
      for (const name of ANCHORS[bus]) {
        const p = this.placement.anchor(name);
        if (p) {
          position = p;
          break;
        }
      }
      setPannerPosition(this.panners[bus], position);
    }
  }

  /** Advances the mix. gains: slider gains (perceptual). */
  step(dt: number, telemetry: Mix.MixTelemetry | undefined, gains: { engine: number; exhaust: number; turbo: number; mechanical: number }): void {
    const ctx = this.ctx;
    this.anchorClock += dt;
    if (this.anchorClock > ANCHOR_INTERVAL) {
      this.anchorClock = 0;
      this.placeEmitters();
    }
    const profile = this.profile;
    const mix = this.mix;
    if (profile && telemetry) {
      Mix.compute(profile, telemetry, { camHigh: this.camHigh }, mix);
    } else {
      for (const name of Mix.LAYERS) mix.layers[name].volume = 0;
    }
    this.active = profile !== undefined;
    for (const name of Mix.LAYERS) {
      const layer = this.layers[name];
      const target = mix.layers[name];
      const buffer = layer.region ? this.bank.get(layer.region) : undefined;
      const goal = buffer ? target.volume : 0;
      layer.volume = ease(layer.volume, goal, dt, VOLUME_TAU);
      layer.speed = ease(layer.speed, target.speed, dt, SPEED_TAU);
      if (goal > 0.002) {
        layer.silent = 0;
        if (!layer.source && buffer) {
          layer.speed = target.speed;
          this.startLayer(layer, buffer, target.speed);
        }
      } else {
        layer.silent += dt;
        if (layer.source && layer.silent > STOP_AFTER && layer.volume < 0.002) this.stopLayer(layer);
      }
      if (layer.source) {
        setParam(layer.gain.gain, layer.volume, ctx);
        setParam(layer.source.playbackRate, clamp(layer.speed, 0.05, MAX_RATE), ctx, 0.01);
      }
    }
    // Buses: settings sliders and the exhaust system.
    for (const bus of Mix.BUSES) {
      const category = Mix.CATEGORY[bus];
      let level = gains.engine * (category === "engine" ? 1 : gains[category]);
      if (bus === "exhaust") level *= mix.exhaustGain;
      setParam(this.faders[bus].gain, clamp(level, 0, 4), ctx, 0.03);
    }
    // An open pipe: the low-pass moves out of the audible range.
    setParam(this.filter.frequency, mix.exhaustOpen ? 20000 : mix.exhaustCutoff, ctx, 0.05);
    setParam(this.lowShelf.gain, mix.lowShelfDb, ctx, 0.05);
    setParam(this.mid.gain, mix.midDb, ctx, 0.05);
  }

  /** A discrete engine event. */
  onEvent(event: { t?: unknown; i?: unknown; kind?: unknown; high?: unknown }, lookup: Mix.Lookup): void {
    if (event.t === "Cam") this.camHigh = event.high === true;
    else if (event.t === "Stop" || event.t === "Stall") this.camHigh = false;
    const profile = this.profile;
    if (!profile) return;
    const sound = Mix.eventSound(profile, event, this.random, lookup);
    if (sound.region && sound.volume > 0.01) this.playShot(sound.bus, sound.region, sound.volume, 0.94 + 0.12 * this.random());
  }

  /** Plays a one-shot region on a bus. */
  playShot(bus: Mix.Bus, region: string, volume: number, speed: number): void {
    const buffer = this.bank.get(region);
    if (!buffer) return;
    const ctx = this.ctx;
    const gain = ctx.createGain();
    gain.gain.value = clamp(volume, 0, 2);
    gain.connect(this.faders[bus] ?? this.faders.block);
    const source = ctx.createBufferSource();
    source.buffer = buffer;
    source.playbackRate.value = speed;
    source.connect(gain);
    source.onended = () => {
      source.disconnect();
      gain.disconnect();
    };
    source.start();
  }

  /** Stops every loop (sound off, or the page was hidden). */
  silence(): void {
    for (const name of Mix.LAYERS) this.stopLayer(this.layers[name]);
  }

  /** Layers currently playing (diagnostics and tests). */
  playing(): string[] {
    return Mix.LAYERS.filter((name) => this.layers[name].source !== undefined);
  }

  dispose(): void {
    this.silence();
    for (const bus of Mix.BUSES) {
      this.faders[bus].disconnect();
      this.panners[bus].disconnect();
    }
    this.filter.disconnect();
    this.lowShelf.disconnect();
    this.mid.disconnect();
  }
}
