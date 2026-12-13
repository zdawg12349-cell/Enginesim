// Plays the current install job on the engine view. The game owns the job
// (startedAt / endsAt in game time) and applies the change when it ends; the
// animation samples the same InstallTimeline from game time, so reopening the
// page mid-job picks it up where it is.
//
// The part being installed is a temporary model until the updated build
// arrives; then the view's own rebuilt slot takes over seamlessly. A
// cancelled job puts the old part back.

import { CF, V3 } from "./math3d";
import type { EngineView, Entry } from "./engineView";
import * as IT from "./installTimeline";

/** How long after a job ends the temporary model waits for the updated build. */
export const HANDOFF_TIMEOUT = 3;

export interface Job {
  action: "Install" | "Remove";
  slot: string;
  partId?: string;
  replacing?: string;
  startedAt: number;
  endsAt: number;
  duration: number;
}

export type AssemblyListener = (kind: IT.EventKind, world: V3, slot: string, event: IT.TimelineEvent) => void;

function sameJob(a: Job | undefined, b: Job | undefined): boolean {
  if (!a || !b) return a === b;
  return a.slot === b.slot && a.partId === b.partId && a.action === b.action && a.startedAt === b.startedAt;
}

export class AssemblyAnimator {
  private job?: Job;
  private timeline?: IT.Timeline;
  private temp?: Entry;
  private lastT = 0;
  private finishedAt?: number;
  private listeners = new Set<AssemblyListener>();

  constructor(private readonly view: EngineView) {}

  onEvent(fn: AssemblyListener): () => void {
    this.listeners.add(fn);
    return () => this.listeners.delete(fn);
  }

  current(): Job | undefined {
    return this.job;
  }

  /** Restores the installed part of the current job's slot. */
  private restoreOld(): void {
    const job = this.job;
    if (!job) return;
    const entry = this.view.entry(job.slot);
    if (entry) {
      this.view.setTransform(entry, CF.identity);
      this.view.setVisible(entry, true);
      for (const index of [...entry.fastenerTransforms.keys()]) this.view.setFastenerTransform(entry, index, undefined);
    }
  }

  private dropTemp(): void {
    if (this.temp) {
      this.view.removeTemporary(this.temp);
      this.temp = undefined;
    }
    this.view.setAutoCut("install", false);
  }

  /**
   * Ends the current job's animation. Not applied: the old part goes back.
   * Applied: the slot was rebuilt, so resetting whatever entry is there now
   * (the new part) is harmless and clears any leftover transform.
   */
  private finish(_applied: boolean): void {
    this.restoreOld();
    this.dropTemp();
    this.job = undefined;
    this.timeline = undefined;
    this.finishedAt = undefined;
  }

  /** Whether the view's build already reflects the job. */
  private applied(job: Job): boolean {
    const installed = this.view.installed;
    if (job.action === "Remove") return installed[job.slot] === undefined;
    return installed[job.slot] === job.partId;
  }

  /** Sets the current job (undefined when idle). Call after updating the view's build. */
  setJob(job: Job | undefined): void {
    if (sameJob(job, this.job)) return;
    if (this.job) this.finish(this.applied(this.job));
    if (!job) return;
    const view = this.view;
    const plan = view.plan;
    if (!plan) return;
    this.job = job;
    const scale = plan.scale;
    let oldInfo: IT.PartInfo | undefined;
    const oldEntry = view.entry(job.slot);
    if (oldEntry && (job.action === "Remove" || job.replacing)) oldInfo = IT.partInfo(oldEntry.build, scale);
    let newInfo: IT.PartInfo | undefined;
    if (job.action === "Install" && job.partId) {
      const temp = view.addTemporary(job.slot, job.partId);
      if (temp) {
        this.temp = temp;
        newInfo = IT.partInfo(temp.build, scale);
        if (temp.build.internal) view.setAutoCut("install", true);
      }
    } else if (oldEntry && oldEntry.build.internal) {
      view.setAutoCut("install", true);
    }
    this.timeline = IT.create(job.action, job.duration, view.benchCFrame(), newInfo, oldInfo);
    this.lastT = -Infinity;
  }

  /** Advances to game time `now`. */
  step(now: number): void {
    const job = this.job;
    const tl = this.timeline;
    if (!job || !tl) return;
    const view = this.view;
    const t = Math.min(Math.max(now - job.startedAt, 0), tl.duration);
    // Joined mid-job: no sounds for what already happened.
    if (this.lastT === -Infinity) this.lastT = t;
    for (const event of IT.eventsBetween(tl, this.lastT, t)) {
      const world = view.mount.mul(view.rock).pointToWorld(event.position);
      if (event.kind === "flash") view.flash(job.slot);
      for (const fn of this.listeners) fn(event.kind, world, job.slot, event);
    }
    this.lastT = t;

    const oldEntry = view.entry(job.slot);
    if (tl.old && oldEntry) this.apply(oldEntry, IT.sampleOld(tl, t));
    if (this.temp) this.apply(this.temp, IT.sampleNew(tl, t));

    if (now >= job.endsAt) {
      if (this.applied(job)) {
        this.finish(true);
      } else {
        this.finishedAt = this.finishedAt ?? now;
        // The change was refused on completion (the game re-validates it).
        if (now - this.finishedAt > HANDOFF_TIMEOUT) this.finish(false);
      }
    }
  }

  private apply(entry: Entry, sample: IT.Sample): void {
    this.view.setTransform(entry, sample.transform);
    this.view.setVisible(entry, sample.visible);
    for (const [index, cf] of sample.fasteners) this.view.setFastenerTransform(entry, index, cf);
  }

  /** Called after the view's build changed: hands over to the rebuilt slot once it shows the job's result. */
  buildChanged(): void {
    const job = this.job;
    if (job && this.applied(job) && this.timeline) {
      const now = job.startedAt + this.lastT;
      if (now >= job.endsAt - 0.05) this.finish(true);
    }
  }

  dispose(): void {
    if (this.job) this.finish(false);
    this.listeners.clear();
  }
}
