// The sound bank: synthesised regions as AudioBuffers, rendered on demand
// by group (an engine's loops, or the shared effects). Rendering runs in a
// worker built from an inline script; where workers are unavailable it runs
// on the page one region at a time between frames.

import { groupJobs, type RegionInfo, type VoiceData } from "./synth";
import { voiceData } from "./voices";

declare const __SYNTH_WORKER__: string | undefined;

export interface RenderedRegion {
  info: RegionInfo;
  data: Float32Array;
}

type Listener = (key: string) => void;

interface PendingGroup {
  id: number;
  resolve: () => void;
  reject: (err: Error) => void;
}

function workerSource(): string | undefined {
  return typeof __SYNTH_WORKER__ === "string" && __SYNTH_WORKER__.length > 0 ? __SYNTH_WORKER__ : undefined;
}

function nextTask(): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, 0));
}

export class SoundBank {
  private readonly buffers = new Map<string, AudioBuffer>();
  private readonly groups = new Map<string, Promise<void>>();
  private readonly listeners = new Set<Listener>();
  private worker?: Worker;
  private workerFailed = false;
  private nextId = 1;
  private readonly pending = new Map<number, PendingGroup>();
  /** Groups finished (for progress display). */
  readonly ready = new Set<string>();
  /** Groups being rendered now. */
  readonly rendering = new Set<string>();
  usedWorker = false;

  constructor(private readonly ctx: BaseAudioContext) {}

  onRegion(fn: Listener): () => void {
    this.listeners.add(fn);
    return () => this.listeners.delete(fn);
  }

  get(key: string): AudioBuffer | undefined {
    return this.buffers.get(key);
  }

  has(key: string): boolean {
    return this.buffers.has(key);
  }

  size(): number {
    return this.buffers.size;
  }

  private store(info: RegionInfo, data: Float32Array): void {
    const buffer = this.ctx.createBuffer(1, Math.max(1, data.length), info.sampleRate);
    buffer.getChannelData(0).set(data);
    this.buffers.set(info.key, buffer);
    for (const fn of this.listeners) fn(info.key);
  }

  private startWorker(): Worker | undefined {
    if (this.worker) return this.worker;
    if (this.workerFailed || typeof Worker === "undefined" || typeof Blob === "undefined" || typeof URL === "undefined") return undefined;
    const source = workerSource();
    if (!source) return undefined;
    try {
      const url = URL.createObjectURL(new Blob([source], { type: "text/javascript" }));
      const worker = new Worker(url);
      URL.revokeObjectURL(url);
      worker.onmessage = (e: MessageEvent) => this.onWorkerMessage(e.data);
      worker.onerror = (e) => {
        e.preventDefault?.();
        this.failWorker(new Error(e.message || "sound worker failed"));
      };
      this.worker = worker;
      this.usedWorker = true;
      return worker;
    } catch {
      this.workerFailed = true;
      return undefined;
    }
  }

  private failWorker(err: Error): void {
    this.workerFailed = true;
    this.worker?.terminate();
    this.worker = undefined;
    for (const p of this.pending.values()) p.reject(err);
    this.pending.clear();
  }

  private onWorkerMessage(message: { id: number; info?: RegionInfo; data?: Float32Array; done?: boolean; error?: string }): void {
    const pending = this.pending.get(message.id);
    if (message.info && message.data) this.store(message.info, message.data);
    if (!pending) return;
    if (message.done) {
      this.pending.delete(message.id);
      pending.resolve();
    } else if (message.error) {
      this.pending.delete(message.id);
      pending.reject(new Error(message.error));
    }
  }

  private renderInWorker(worker: Worker, group: string, voice: VoiceData | undefined): Promise<void> {
    return new Promise((resolve, reject) => {
      const id = this.nextId++;
      this.pending.set(id, { id, resolve, reject });
      worker.postMessage({ id, group, voice });
    });
  }

  private async renderHere(group: string, voice: VoiceData | undefined): Promise<void> {
    for (const job of groupJobs(group, voice)) {
      if (this.buffers.has(job.info.key)) continue;
      await nextTask();
      this.store(job.info, job.render());
    }
  }

  /** Renders a group once (later calls share the same promise). */
  ensure(group: string): Promise<void> {
    const existing = this.groups.get(group);
    if (existing) return existing;
    const voice = group === "fx" ? undefined : voiceData(group.split(":")[0]);
    this.rendering.add(group);
    const run = async (): Promise<void> => {
      const worker = this.startWorker();
      if (worker) {
        try {
          await this.renderInWorker(worker, group, voice);
          return;
        } catch {
          // The worker failed (blocked or crashed): render here instead.
        }
      }
      await this.renderHere(group, voice);
    };
    const promise = run().then(
      () => {
        this.rendering.delete(group);
        this.ready.add(group);
      },
      (err: unknown) => {
        this.rendering.delete(group);
        this.groups.delete(group);
        throw err;
      },
    );
    this.groups.set(group, promise);
    return promise;
  }

  dispose(): void {
    this.worker?.terminate();
    this.worker = undefined;
    this.pending.clear();
    this.listeners.clear();
  }
}
