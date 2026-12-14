// All game audio.
//
//   engine emitters (panners) ─┐
//   tool (install) sounds ─────┴─> glue compressor ─┐
//   interface sounds -> UI gain ──────────────────────┴─> master gain
//                                                      -> limiter -> speakers
//
// Volume sliders (Settings): master, engine, exhaust, turbo, mechanical, ui.
// Browsers only allow sound after the player interacts with the page, so the
// audio context starts on the first click, tap or key press. Sounds are
// synthesised on demand: the engine on the stand first, the effects next.

import type { Game } from "../game/game";
import type { Note } from "../game/economy";
import type { SimEvent } from "../sim/engineSimulation";
import { V3 } from "../view/math3d";
import { SoundBank } from "./bank";
import { EngineAudio, type Placement } from "./engineAudio";
import * as Mix from "./mix";
import { regionInfo } from "./voices";

export interface ListenerPose {
  position: V3;
  forward: V3;
  up: V3;
}

export interface AudioHost {
  placement: Placement;
  /** Camera pose (undefined: a fixed spot in front of the stand). */
  listener(): ListenerPose | undefined;
}

export type AudioState = "locked" | "loading" | "ready" | "unsupported" | "error";

export const UI_SOUNDS = ["click", "hover", "toggle", "purchase", "error", "success", "notify"] as const;
export type UiSound = (typeof UI_SOUNDS)[number];

const TOOL_REACH = 90;

type AudioContextCtor = new (options?: AudioContextOptions) => AudioContext;

function contextClass(): AudioContextCtor | undefined {
  if (typeof window === "undefined") return undefined;
  const w = window as unknown as { AudioContext?: AudioContextCtor; webkitAudioContext?: AudioContextCtor };
  return w.AudioContext ?? w.webkitAudioContext;
}

/** UI sound for a notification. */
export function noteSound(kind: Note["kind"]): UiSound | undefined {
  switch (kind) {
    case "Error":
      return "error";
    case "Purchase":
      return "purchase";
    case "Challenge":
    case "Achievement":
    case "Repair":
      return "success";
    case "Failure":
      return undefined; // the engine's own failure sound plays
    default:
      return "notify";
  }
}

export class AudioController {
  private readonly game: Game;
  private readonly host: AudioHost;
  private readonly random: () => number;
  private ctx?: AudioContext;
  private bank?: SoundBank;
  private engine?: EngineAudio;
  private glue?: DynamicsCompressorNode;
  private master?: GainNode;
  private uiGain?: GainNode;
  private state: AudioState;
  private readonly unsubscribe: (() => void)[] = [];
  private readonly statusListeners = new Set<(state: AudioState) => void>();
  private loadingGroups = 0;
  private wanted = "";
  private errorText?: string;
  private visibilityHandler?: () => void;

  constructor(game: Game, host: AudioHost, random: () => number = Math.random) {
    this.game = game;
    this.host = host;
    this.random = random;
    this.state = contextClass() ? "locked" : "unsupported";
    this.unsubscribe.push(
      game.on("sim", ({ visitor, events }) => {
        if (visitor !== (game.focus === "visitor")) return;
        this.onEngineEvents(events);
      }),
      game.on("note", (note) => {
        const sound = noteSound(note.kind);
        if (sound) this.playUi(sound, 0.5);
      }),
    );
  }

  // ----- status ---------------------------------------------------------------------

  status(): { state: AudioState; loading: number; error?: string; worker: boolean } {
    return { state: this.state, loading: this.loadingGroups, error: this.errorText, worker: this.bank?.usedWorker ?? false };
  }

  onStatus(fn: (state: AudioState) => void): () => void {
    this.statusListeners.add(fn);
    return () => this.statusListeners.delete(fn);
  }

  private setState(state: AudioState): void {
    if (this.state === state) return;
    this.state = state;
    for (const fn of this.statusListeners) fn(state);
  }

  // ----- start-up ---------------------------------------------------------------------

  /** Starts (or resumes) the audio context. Call from a user gesture. */
  unlock(): void {
    const Ctor = contextClass();
    if (!Ctor) {
      this.setState("unsupported");
      return;
    }
    if (!this.ctx) {
      try {
        this.ctx = new Ctor({ latencyHint: "interactive" });
      } catch (err) {
        this.errorText = err instanceof Error ? err.message : String(err);
        this.setState("error");
        return;
      }
      this.buildGraph(this.ctx);
      if (typeof document !== "undefined") {
        this.visibilityHandler = () => {
          if (!this.ctx) return;
          // Hidden tabs stop animating (and the engine with them): pause the sound too.
          if (document.hidden) void this.ctx.suspend();
          else void this.ctx.resume();
        };
        document.addEventListener("visibilitychange", this.visibilityHandler);
      }
    }
    if (this.ctx.state !== "running") void this.ctx.resume();
    this.setState(this.loadingGroups > 0 ? "loading" : "ready");
    this.refresh();
  }

  private buildGraph(ctx: AudioContext): void {
    const glue = ctx.createDynamicsCompressor();
    glue.threshold.value = -16;
    glue.ratio.value = 3;
    glue.attack.value = 0.008;
    glue.release.value = 0.18;
    glue.knee.value = 6;
    const master = ctx.createGain();
    master.gain.value = 0.64;
    const limiter = ctx.createDynamicsCompressor();
    limiter.threshold.value = -1;
    limiter.ratio.value = 20;
    limiter.attack.value = 0.001;
    limiter.release.value = 0.12;
    limiter.knee.value = 0;
    const uiGain = ctx.createGain();
    glue.connect(master);
    uiGain.connect(master);
    master.connect(limiter);
    limiter.connect(ctx.destination);
    this.glue = glue;
    this.master = master;
    this.uiGain = uiGain;
    this.bank = new SoundBank(ctx);
    this.engine = new EngineAudio(ctx, glue, this.bank, this.host.placement, this.random);
  }

  /** Points the engine sound at the build on the stand and renders what it needs. */
  private refresh(): void {
    const engine = this.engine;
    const bank = this.bank;
    if (!engine || !bank) return;
    const build = this.game.focusedBuild();
    engine.setBuild(build?.engineId, build?.installed, regionInfo);
    const profile = engine.profile;
    const groups = profile ? Mix.groupsFor(profile, regionInfo) : ["fx"];
    // The starter and idle first, the shared effects next, then the rest.
    const order = (g: string): number => (g.endsWith(":aux") ? 0 : g.endsWith(":base") || g.endsWith(":EL") ? 1 : g === "fx" ? 2 : 3);
    groups.sort((a, b) => order(a) - order(b));
    const key = groups.join("|");
    if (key === this.wanted) return;
    this.wanted = key;
    void this.load(groups);
  }

  private async load(groups: string[]): Promise<void> {
    const bank = this.bank;
    if (!bank) return;
    const todo = groups.filter((g) => !bank.ready.has(g));
    if (todo.length === 0) return;
    this.loadingGroups += todo.length;
    this.setState("loading");
    for (const group of todo) {
      try {
        await bank.ensure(group);
      } catch (err) {
        this.errorText = err instanceof Error ? err.message : String(err);
      }
      this.loadingGroups--;
    }
    if (this.loadingGroups <= 0) {
      this.loadingGroups = 0;
      this.setState(this.errorText && bank.size() === 0 ? "error" : "ready");
    }
  }

  // ----- events -----------------------------------------------------------------------

  private onEngineEvents(events: SimEvent[]): void {
    const engine = this.engine;
    if (!engine || !this.ctx) return;
    for (const event of events) engine.onEvent(event, regionInfo);
  }

  /** An install animation beat at a world position. */
  onAssembly(kind: string, world: V3): void {
    if (!this.ctx || !this.bank || !this.glue) return;
    if (kind === "flash") {
      this.playUi("success", 0.5);
      return;
    }
    const sound = Mix.toolSound(kind, this.random);
    if (!sound.region) return;
    const listener = this.listenerPose();
    if (listener.position.sub(world).magnitude > TOOL_REACH) return;
    const buffer = this.bank.get(sound.region);
    if (!buffer) return;
    const ctx = this.ctx;
    const volumes = Mix.volumes(this.game.profile.settings.volumes);
    const gain = ctx.createGain();
    // Tool sounds follow the "mechanical" slider.
    gain.gain.value = sound.volume * Mix.sliderGain(volumes.mechanical);
    const panner = ctx.createPanner();
    panner.panningModel = "equalpower";
    panner.distanceModel = "inverse";
    panner.refDistance = 8;
    panner.rolloffFactor = 0.8;
    if (panner.positionX) {
      panner.positionX.value = world.x;
      panner.positionY.value = world.y;
      panner.positionZ.value = world.z;
    } else {
      (panner as unknown as { setPosition(x: number, y: number, z: number): void }).setPosition(world.x, world.y, world.z);
    }
    const source = ctx.createBufferSource();
    source.buffer = buffer;
    source.playbackRate.value = sound.speed;
    source.connect(gain);
    gain.connect(panner);
    panner.connect(this.glue);
    source.onended = () => {
      source.disconnect();
      gain.disconnect();
      panner.disconnect();
    };
    source.start();
  }

  /** A 2D interface sound. */
  playUi(name: UiSound, volume = 0.6): void {
    const ctx = this.ctx;
    const buffer = this.bank?.get("ui_" + name);
    if (!ctx || !buffer || !this.uiGain || ctx.state !== "running") return;
    const gain = ctx.createGain();
    gain.gain.value = volume;
    const source = ctx.createBufferSource();
    source.buffer = buffer;
    source.connect(gain);
    gain.connect(this.uiGain);
    source.onended = () => {
      source.disconnect();
      gain.disconnect();
    };
    source.start();
  }

  // ----- frame ------------------------------------------------------------------------

  private listenerPose(): ListenerPose {
    const pose = this.host.listener();
    if (pose) return pose;
    const origin = this.host.placement.origin();
    return { position: origin.add(new V3(-6, 3, -16)), forward: new V3(6, -3, 16).unit, up: V3.Y };
  }

  private placeListener(ctx: AudioContext): void {
    const { position: p, forward: f, up: u } = this.listenerPose();
    const l = ctx.listener;
    if (l.positionX) {
      const t = ctx.currentTime;
      l.positionX.setTargetAtTime(p.x, t, 0.02);
      l.positionY.setTargetAtTime(p.y, t, 0.02);
      l.positionZ.setTargetAtTime(p.z, t, 0.02);
      l.forwardX.setTargetAtTime(f.x, t, 0.02);
      l.forwardY.setTargetAtTime(f.y, t, 0.02);
      l.forwardZ.setTargetAtTime(f.z, t, 0.02);
      l.upX.setTargetAtTime(u.x, t, 0.02);
      l.upY.setTargetAtTime(u.y, t, 0.02);
      l.upZ.setTargetAtTime(u.z, t, 0.02);
    } else {
      const legacy = l as unknown as { setPosition(x: number, y: number, z: number): void; setOrientation(...v: number[]): void };
      legacy.setPosition(p.x, p.y, p.z);
      legacy.setOrientation(f.x, f.y, f.z, u.x, u.y, u.z);
    }
  }

  step(dt: number): void {
    const ctx = this.ctx;
    const engine = this.engine;
    if (!ctx || !engine || ctx.state !== "running") return;
    this.refresh();
    const volumes = Mix.volumes(this.game.profile.settings.volumes);
    const t = ctx.currentTime;
    this.master?.gain.setTargetAtTime(Mix.sliderGain(volumes.master), t, 0.03);
    this.uiGain?.gain.setTargetAtTime(Mix.sliderGain(volumes.ui), t, 0.03);
    this.placeListener(ctx);
    const snapshot = this.game.focused()?.sim.snapshot();
    engine.step(dt, snapshot, {
      engine: Mix.sliderGain(volumes.engine),
      exhaust: Mix.sliderGain(volumes.exhaust),
      turbo: Mix.sliderGain(volumes.turbo),
      mechanical: Mix.sliderGain(volumes.mechanical),
    });
  }

  /** Loops playing now (diagnostics). */
  playing(): string[] {
    return this.engine?.playing() ?? [];
  }

  dispose(): void {
    for (const off of this.unsubscribe) off();
    if (this.visibilityHandler) document.removeEventListener("visibilitychange", this.visibilityHandler);
    this.engine?.dispose();
    this.bank?.dispose();
    void this.ctx?.close();
    this.ctx = undefined;
    this.statusListeners.clear();
  }
}
