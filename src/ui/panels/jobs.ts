// Assembly queue: the job on the stand with live progress and the jobs
// waiting behind it (each one an animated install or removal).

import type { EngineDef } from "../../data/engines";
import { SLOT_BY_KEY, slotDisplayName } from "../../data/slots";
import type { PlanView } from "../../game/game";
import { type Bar, bar, button, card, caption, clear, empty, heading, label, muted } from "../dom";
import * as Fmt from "../fmt";
import { type Ctx, type Panel, partName, scrolling, set } from "../panel";
import { colors } from "../theme";

/** Human description of a job. */
export function describe(job: PlanView, engine?: EngineDef): string {
  const slot = SLOT_BY_KEY[job.slot];
  const slotName = slot ? slotDisplayName(slot, engine) : String(job.slot);
  if (job.action === "Remove") return `Remove ${partName(job.replacing ?? job.partId)} (${slotName})`;
  if (job.replacing) return `Swap ${partName(job.replacing)} → ${partName(job.partId)}`;
  return `Install ${partName(job.partId)} (${slotName})`;
}

/** Progress 0..1 and seconds left of a running job at game time `now`. */
export function progress(job: { startedAt: number; endsAt: number }, now: number): [number, number] {
  const duration = Math.max(job.endsAt - job.startedAt, 1e-3);
  const f = Math.min(1, Math.max(0, (now - job.startedAt) / duration));
  return [f, Math.max(0, job.endsAt - now)];
}

export function create(ctx: Ctx): Panel {
  const { root, body } = scrolling("jobs");
  const state = ctx.state;
  let liveBar: Bar | undefined;
  let remaining: HTMLElement | undefined;

  const refresh = (): void => {
    clear(body);
    liveBar = undefined;
    remaining = undefined;
    const build = state.activeBuild();
    const engine = state.engineOf(build);
    const jobs = state.jobs;
    if (!jobs.current && jobs.queued.length === 0) {
      body.appendChild(empty("Nothing on the stand. Install parts from the Parts or Checklist tab.", "Checklist", () => ctx.open("checklist")));
    }
    if (jobs.current) {
      const [f, left] = progress(jobs.current, state.time());
      liveBar = bar(f, colors.accent, 10, "Progress");
      remaining = muted(`${Fmt.duration(left)} left`);
      body.appendChild(card({ name: "Current" }, caption("ON THE STAND", colors.accent), heading(describe(jobs.current, engine)), liveBar.el, remaining));
    }
    jobs.queued.forEach((job, i) => {
      body.appendChild(card({ name: `Queued${i + 1}` }, label(`${i + 1}. ${describe(job, engine)}`), muted(Fmt.duration(job.duration))));
    });
    if (jobs.current || jobs.queued.length > 0) {
      const total = jobs.queued.reduce((sum, job) => sum + job.duration, jobs.current ? Math.max(0, jobs.current.endsAt - state.time()) : 0);
      body.appendChild(muted(`${jobs.queued.length + (jobs.current ? 1 : 0)} job(s), about ${Fmt.duration(total)} in total.`));
      body.appendChild(button("Cancel all work", () => ctx.request("CancelJobs"), "danger", { name: "Cancel" }));
      body.appendChild(muted("Parts you bought stay in your inventory. A job that is cancelled half way leaves the part where it was."));
    }
    body.appendChild(
      muted(
        state.settings().fastInstall
          ? "Fast install is on (Settings): animations are shortened."
          : "Tip: turn on Fast install in Settings for quicker jobs. Work carries on while you browse other tabs.",
      ),
    );
  };

  const panel: Panel = {
    id: "jobs",
    title: "Assembly queue",
    el: root,
    refresh,
    step: () => {
      const current = state.jobs.current;
      if (current && liveBar && remaining) {
        const [f, left] = progress(current, state.time());
        liveBar.set(f);
        remaining.textContent = `${Fmt.duration(left)} left`;
      }
    },
    watches: set("jobs", "builds", "activeBuild", "settings"),
  };
  return panel;
}
