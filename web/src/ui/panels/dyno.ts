// Dyno: warm-up and a full-throttle sweep run by the same simulation that
// drives the sound and animation. Live power / torque curves, peaks, the
// result with its payout, and comparison with earlier runs.

import type { CurvePoint, ResultSummary } from "../../game/profile";
import type { Sample } from "../../sim/dyno";
import * as Units from "../../util/units";
import { button, buttonRow, caption, card, clear, empty, h, heading, label, muted, pill, pills, setEnabled, stat } from "../dom";
import * as Fmt from "../fmt";
import { Graph, type Series, niceMax } from "../graph";
import { type Ctx, type Panel, focusedBuild, scrolling, set } from "../panel";
import type { DynoView } from "../state";
import { colors } from "../theme";

export const PHASES: Record<string, string> = {
  Starting: "Starting the engine",
  Warmup: "Warming up to operating temperature",
  Stabilize: "Stabilising at the start RPM",
  Sweep: "Full-throttle sweep",
  Cooldown: "Cooling down",
  Done: "Finished",
  Aborted: "Aborted",
};

/** Curve points [rpm, hp, torqueNm, boost] from live samples or a stored result. */
export function curve(source: readonly Sample[] | ResultSummary | undefined): CurvePoint[] {
  if (!source) return [];
  if (!Array.isArray(source)) return (source as ResultSummary).curve.map((p) => [p[0], p[1], p[2], p[3] ?? 0]);
  const out: CurvePoint[] = (source as readonly Sample[])
    .filter((s) => Number.isFinite(s.rpm))
    .map((s) => [s.rpm, Number.isFinite(s.hp) ? s.hp : Units.hpFromTorque(s.torque, s.rpm), s.torque, s.boost ?? 0]);
  out.sort((a, b) => a[0] - b[0]);
  return out;
}

/** Peak power and torque of a curve: [hp, hpRpm, torque, torqueRpm]. */
export function peaks(points: readonly CurvePoint[]): [number, number, number, number] {
  let hp = 0;
  let hpRpm = 0;
  let tq = 0;
  let tqRpm = 0;
  for (const p of points) {
    if (p[1] > hp) [hp, hpRpm] = [p[1], p[0]];
    if (p[2] > tq) [tq, tqRpm] = [p[2], p[0]];
  }
  return [hp, hpRpm, tq, tqRpm];
}

export function create(ctx: Ctx): Panel {
  const { root, body } = scrolling("dyno");
  const state = ctx.state;
  const graph = new Graph(240, "RPM");
  let showIndex = 0;
  let compareIndex: number | undefined = 1;
  let liveCount = -1;
  let liveLabel: HTMLElement | undefined;
  let wasActive = false;

  const draw = (main: CurvePoint[], other: CurvePoint[] | undefined, redline: number, empty = "No run yet: press Run dyno"): void => {
    const units = ctx.units();
    const series: Series[] = [];
    const add = (points: CurvePoint[], dim: boolean): void => {
      series.push({ points: points.map((p) => [p[0], p[1]]), color: dim ? colors.previous : colors.power, axis: "left", thickness: dim ? 2 : 3, alpha: dim ? 0.65 : 1, dashed: dim });
      series.push({
        points: points.map((p) => [p[0], Fmt.torqueValue(p[2], units)]),
        color: dim ? colors.previous : colors.torque,
        axis: "right",
        thickness: dim ? 2 : 3,
        alpha: dim ? 0.65 : 1,
        dashed: dim,
      });
    };
    if (other) add(other, true);
    add(main, false);
    let maxHp = 0;
    let maxTq = 0;
    let minRpm = Infinity;
    let maxRpm = 0;
    for (const points of [main, other ?? []]) {
      for (const p of points) {
        maxHp = Math.max(maxHp, p[1]);
        maxTq = Math.max(maxTq, Fmt.torqueValue(p[2], units));
        minRpm = Math.min(minRpm, p[0]);
        maxRpm = Math.max(maxRpm, p[0]);
      }
    }
    if (minRpm === Infinity) {
      minRpm = 1000;
      maxRpm = Math.max(redline, 2000);
    }
    minRpm = Math.floor(minRpm / 500) * 500;
    maxRpm = Math.max(Math.ceil(maxRpm / 500) * 500, minRpm + 1000);
    graph.setLabels("RPM", "hp", Fmt.torqueUnit(units));
    // Before the first run: a sensible empty scale and a prompt.
    graph.emptyText = main.length === 0 && !other ? empty : "";
    graph.set(series, [minRpm, maxRpm], niceMax(maxHp > 0 ? maxHp : 200), niceMax(maxTq > 0 ? maxTq : 200));
  };

  const resultCard = (run: DynoView): HTMLElement | undefined => {
    const result = run.result;
    if (!result) return undefined;
    const units = ctx.units();
    const el = card({ name: "Result" }, caption(run.visitor ? "VISITOR RUN" : "LAST RUN"));
    if (!result.valid) el.appendChild(label("Run not counted: " + (result.reason ?? "invalid"), colors.danger));
    const s = result.summary;
    if (s) {
      const peak = heading(Fmt.power(s.peakHp, units), "big");
      peak.style.color = colors.power;
      el.appendChild(peak);
      el.appendChild(stat("Peak power at", Fmt.rpm(s.peakHpRpm)));
      el.appendChild(stat("Peak torque", `${Fmt.torque(s.peakTorque, units)} @ ${Fmt.rpm(s.peakTorqueRpm)}`, colors.torque));
      if (s.maxBoost > 1) el.appendChild(stat("Max boost", Fmt.boost(s.maxBoost, units), colors.boost));
      el.appendChild(stat("Max exhaust temperature", Fmt.temp(s.maxEgt, units)));
      el.appendChild(stat("Richest mixture", Fmt.lambda(s.minLambda, s.diesel)));
      if (s.knockSeconds > 0.05) el.appendChild(stat("Knock", `${s.knockSeconds.toFixed(1)} s`, colors.warn));
      el.appendChild(
        pills(s.naturallyAspirated && pill("Naturally aspirated", colors.info), s.stockBlock && pill("Stock block", colors.info), s.diesel && pill("Diesel", colors.info)),
      );
    }
    if (result.valid && result.reward > 0) el.appendChild(stat("Payout", Fmt.money(result.reward), colors.good));
    if (result.newRecords.length > 0) el.appendChild(label(`New record on: ${result.newRecords.join(", ")}`, colors.accent));
    if (result.damageTaken > 0.5) el.appendChild(stat("Damage during the run", `${result.damageTaken.toFixed(0)} health`, colors.danger));
    if (result.failure) el.appendChild(label(result.failure, colors.danger));
    return el;
  };

  const refresh = (): void => {
    graph.el.remove();
    clear(body);
    liveLabel = undefined;
    liveCount = -1;
    const info = focusedBuild(state);
    if (!info) {
      body.appendChild(empty("Select or create a build first.", "Builds", () => ctx.open("builds")));
      return;
    }
    const { build, engine } = info;
    const visitor = state.visiting();
    const run = state.focusedDyno();
    const running = run !== undefined && run.active;
    wasActive = running;
    const units = ctx.units();

    liveLabel = heading(running ? PHASES[run.phase] ?? run.phase : "Ready");
    const control = card({ name: "Control" }, visitor ? muted(`Visiting: ${build.name} (${engine.name}). Visitor runs earn nothing and are not saved.`) : null, liveLabel);
    const runButton = button(running ? "Abort run" : "Run dyno", () => ctx.request(running ? "AbortDyno" : "RunDyno"), running ? "danger" : "primary", { name: "RunAbort" });
    if (!running) {
      const spec = info.spec;
      const cooldown = ctx.game.dynoCooldown();
      if (spec && !spec.canStart) setEnabled(runButton, false, spec.blockers[0] ?? "The engine is not fully assembled.");
      else if (state.details?.failed) setEnabled(runButton, false, "The engine is broken. Repair it first.");
      else if (!visitor && state.busy()) setEnabled(runButton, false, "Wait for the installation work to finish.");
      else if (state.dyno && state.dyno.active) setEnabled(runButton, false, "Another dyno run is in progress.");
      else if (cooldown > 0) setEnabled(runButton, false, `The dyno is cooling down (${Math.ceil(cooldown)} s).`);
    }
    control.appendChild(buttonRow([runButton]));
    control.appendChild(
      muted("The run warms the engine up, holds the start RPM, then sweeps at full throttle to the rev limit. Power is computed from measured torque: hp = lb-ft × RPM / 5252."),
    );
    body.appendChild(control);

    body.appendChild(graph.el);
    const results = build.results;
    if (running) draw(curve(run.samples), undefined, engine.redline, "The curve is drawn during the full-throttle sweep");
    else if (results[showIndex]) {
      const other = compareIndex !== undefined && compareIndex !== showIndex ? results[compareIndex] : undefined;
      draw(curve(results[showIndex]), other ? curve(other) : undefined, engine.redline);
    } else if (state.lastDyno && state.lastDyno.visitor === visitor && state.lastDyno.samples.length > 0) {
      draw(curve(state.lastDyno.samples), undefined, engine.redline);
    } else draw([], undefined, engine.redline);
    body.appendChild(
      pills(
        pill("Power (hp)", colors.power),
        pill(`Torque (${Fmt.torqueUnit(units)})`, colors.torque),
        !running && compareIndex !== undefined && compareIndex !== showIndex && results[compareIndex] ? pill("Comparison (dashed)", colors.previous) : null,
      ),
    );

    const last = state.lastDyno;
    if (!running && last && last.visitor === visitor) {
      const el = resultCard(last);
      if (el) body.appendChild(el);
    }

    if (results.length > 0) {
      const history = card({ name: "History" }, caption("SAVED RUNS (this build, newest first)"));
      results.forEach((result, i) => {
        const row = h("div", { class: "history-row", name: `Run${i + 1}` });
        row.appendChild(stat(`${i + 1}. ${result.label}`, `${Fmt.power(result.peakHp, units)}  ·  ${Fmt.torque(result.peakTorque, units)}`, i === showIndex ? colors.accent : undefined));
        row.appendChild(
          buttonRow([
            button(
              "Show",
              () => {
                showIndex = i;
                if (compareIndex === i) compareIndex = undefined;
                panel.refresh();
              },
              i === showIndex ? "primary" : "ghost",
              { name: "Show" },
            ),
            button(
              compareIndex === i ? "Comparing" : "Compare",
              () => {
                compareIndex = compareIndex === i ? undefined : i;
                panel.refresh();
              },
              compareIndex === i ? "secondary" : "ghost",
              { name: "Compare" },
            ),
          ]),
        );
        history.appendChild(row);
      });
      if (build.bestResult) history.appendChild(stat("Best ever on this build", Fmt.power(build.bestResult.peakHp, units), colors.good));
      body.appendChild(history);
    } else if (!visitor) {
      body.appendChild(muted("Valid runs are saved with the build (the last few, plus the best ever)."));
    }
  };

  const panel: Panel = {
    id: "dyno",
    title: "Dyno",
    el: root,
    refresh,
    step: () => {
      const run = state.focusedDyno();
      const active = run !== undefined && run.active;
      if (active !== wasActive) {
        // A run started or ended without a "dyno" refresh reaching this panel yet.
        if (!active) return;
        refresh();
        return;
      }
      if (!run || !active) return;
      if (liveLabel) {
        let text = PHASES[run.phase] ?? run.phase;
        if (run.phase === "Sweep" && run.samples.length > 0) {
          const s = run.samples[run.samples.length - 1];
          text += `  ·  ${Fmt.rpm(s.rpm)}  ·  ${s.hp.toFixed(0)} hp`;
        } else if (run.phase === "Warmup") {
          const t = state.telemetry();
          if (t) text += `  ·  coolant ${Fmt.temp(t.coolant, ctx.units())}`;
        }
        liveLabel.textContent = text;
      }
      if (run.samples.length !== liveCount) {
        liveCount = run.samples.length;
        const info = focusedBuild(state);
        draw(curve(run.samples), undefined, info ? info.engine.redline : 7000, "The curve is drawn during the full-throttle sweep");
      }
    },
    watches: set("builds", "activeBuild", "dyno", "settings", "focus", "jobs", "engine"),
    opened: () => {
      showIndex = 0;
      compareIndex = 1;
    },
    closed: () => {},
  };
  return panel;
}
