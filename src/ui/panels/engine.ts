// Engine: start/stop and throttle control, live readings, active warnings
// with their explanations, component health with the cause of any damage,
// and repairs / rebuilds priced from the parts involved.

import * as Progression from "../../data/progression";
import * as Compat from "../../sim/compatibility";
import * as Damage from "../../sim/damage";
import type { Snapshot } from "../../sim/engineSimulation";
import * as Units from "../../util/units";
import { bar, button, buttonRow, caption, card, clear, empty, h, heading, label, muted, setEnabled, stat, statValue } from "../dom";
import * as Fmt from "../fmt";
import { type Ctx, type Panel, focusedBuild, scrolling, set } from "../panel";
import { colors, healthColor } from "../theme";

/** Live readings shown for a snapshot. */
export function readings(t: Partial<Snapshot>, units: Fmt.UnitSystem, diesel: boolean): [string, string][] {
  const rpm = t.rpm ?? 0;
  const torque = t.torque ?? 0;
  const hp = rpm > 0 ? Units.hpFromTorque(Math.max(torque, 0), rpm) : 0;
  const boost = Math.max(0, (t.map ?? Units.P_ATM) - Units.P_ATM);
  const rows: [string, string][] = [
    ["Engine speed", Fmt.rpm(rpm)],
    ["Throttle", Fmt.percent(t.throttle ?? 0)],
    ["Torque", Fmt.torque(torque, units)],
    ["Power", Fmt.power(hp, units)],
    ["Coolant", Fmt.temp(t.coolant ?? 20, units)],
    ["Oil temperature", Fmt.temp(t.oil ?? 20, units)],
    ["Oil pressure", Fmt.pressureBar(t.oilPressure ?? 0, units)],
    ["Exhaust gas", Fmt.temp(t.egt ?? 20, units)],
    ["Mixture", Fmt.lambda(t.lambda ?? 1, diesel)],
    [diesel ? "Injection timing" : "Ignition timing", `${(t.timing ?? 0).toFixed(1)}° BTDC`],
    ["Injector duty", Fmt.percent(t.injectorDuty ?? 0)],
  ];
  if (t.turbos) {
    rows.push(["Boost", Fmt.boost(boost, units)]);
    rows.push(["Charge air", Fmt.temp(t.chargeTemp ?? 25, units)]);
  }
  if ((t.knockRetard ?? 0) > 0.05) rows.push(["Knock retard", `${(t.knockRetard ?? 0).toFixed(1)}°`]);
  return rows;
}

export function create(ctx: Ctx): Panel {
  const { root, body } = scrolling("engine");
  const state = ctx.state;
  const readingValues = new Map<string, HTMLElement>();
  let statusEl: HTMLElement | undefined;
  let startButton: HTMLButtonElement | undefined;
  let wasRunning: boolean | undefined;

  const statusText = (t: Snapshot | undefined): [string, string] => {
    const details = state.details;
    if (details?.failed) return ["FAILED — " + (details.failure ?? "engine damaged"), colors.danger];
    if (!t) return ["Stopped", colors.muted];
    if (details?.dyno) return ["On the dyno", colors.accent];
    if (t.cranking) return ["Cranking…", colors.warn];
    if (t.running) return [t.limiter ? "Running — on the limiter" : "Running", colors.good];
    if (t.rpm > 30) return ["Spinning down", colors.muted];
    return ["Stopped", colors.muted];
  };

  const refresh = (): void => {
    clear(body);
    readingValues.clear();
    statusEl = undefined;
    const info = focusedBuild(state);
    if (!info) {
      body.appendChild(empty("Select or create a build first.", "Builds", () => ctx.open("builds")));
      return;
    }
    const { build, engine } = info;
    const visitor = state.visiting();
    const details = state.details;
    const t = state.telemetry();
    const running = t !== undefined && (t.running || t.cranking);
    wasRunning = running;
    const diesel = engine.fuel === "Diesel";

    // Control.
    const [text, color] = statusText(t);
    statusEl = heading(text);
    statusEl.style.color = color;
    const control = card({ name: "Control" }, visitor ? muted(`Visiting: ${build.name} (${engine.name})`) : null, statusEl);
    const [canStart, missing] = Compat.canStart(engine, build.installed);
    startButton = button(running ? "Stop engine" : "Start engine", () => ctx.request(running ? "StopEngine" : "StartEngine"), running ? "danger" : "good", { name: "StartStop" });
    if (!running) {
      if (!canStart) setEnabled(startButton, false, missing[0]);
      else if (details?.failed) setEnabled(startButton, false, "The engine has failed: repair or rebuild it.");
      else if (!visitor && state.busy()) setEnabled(startButton, false, "Wait for the installation work to finish.");
    } else if (details?.dyno) setEnabled(startButton, false, "Abort the dyno run to stop the engine.");
    const controlling = ctx.app.control.on;
    const pedal = button(
      controlling ? "Hide pedal (F)" : "Show pedal (F)",
      () => {
        ctx.app.control.set(!ctx.app.control.on);
        panel.refresh();
      },
      "secondary",
      { name: "Control" },
    );
    control.appendChild(buttonRow([startButton, pedal]));
    if (!running && !canStart) missing.slice(0, 3).forEach((why) => control.appendChild(muted("• " + why)));
    control.appendChild(
      muted(
        ctx.touch
          ? "Show the pedal and slide it up to rev; hold LAUNCH for the two-step."
          : "Keyboard: W for full throttle (hold Shift for half), 1–9 hold 10–90 %, 0 lets go, Space holds launch control. A gamepad's right trigger and X work too.",
      ),
    );
    body.appendChild(control);

    // Live readings.
    const live = card({ name: "Live" }, caption("LIVE"));
    for (const [name, value] of readings(t ?? {}, ctx.units(), diesel)) {
      const row = stat(name, value);
      readingValues.set(name, statValue(row));
      live.appendChild(row);
    }
    body.appendChild(live);

    // Warnings.
    const warnings = details?.warnings ?? [];
    if (warnings.length > 0) {
      const el = card({ name: "Warnings" }, caption("WARNINGS", colors.warn));
      for (const code of warnings) {
        const w = Damage.WARNINGS[code];
        el.appendChild(label(w ? w.text : code, w && w.severity >= 3 ? colors.danger : colors.warn, "small"));
      }
      body.appendChild(el);
    }

    // Condition.
    const health = details?.health ?? build.health;
    const causes = details?.causes ?? {};
    const cond = card({ name: "Health" }, caption("CONDITION"));
    for (const key of Damage.COMPONENTS) {
      const value = health[key];
      if (value === undefined || (key === "Turbo" && !build.installed.Turbo)) continue;
      const c = healthColor(value / 100);
      cond.appendChild(
        h(
          "div",
          { class: "health-row", name: `Health_${key}` },
          stat(Damage.componentName(engine, key), `${Math.round(value)}%`, c),
          bar(value / 100, c, 6).el,
          causes[key] && value < 100 ? label(causes[key], colors.warn, "small") : null,
        ),
      );
    }
    const wear = details?.wear ?? build.wear;
    cond.appendChild(stat("Wear (bearings, rings, seals)", `${wear.toFixed(1)}%`, healthColor(1 - wear / 100)));
    cond.appendChild(
      muted("Wear raises friction and oil consumption; a rebuild restores it. Damage only comes from what the engine did (heat, knock, over-revving, lean running, boost) and every cause is shown above."),
    );
    if (visitor) {
      cond.appendChild(muted("A visiting build starts healthy and is not saved: run it as hard as you like."));
    } else {
      const [repairCost] = Progression.repairCost(engine, build.installed, health);
      const rebuildCost = Progression.rebuildCost(engine, build.installed, wear);
      const repair = button(repairCost > 0 ? "Repair " + Fmt.money(repairCost) : "Nothing to repair", () => ctx.request("Repair"), "primary", { name: "Repair" });
      if (repairCost <= 0) setEnabled(repair, false, "Nothing needs repairing.");
      else if (running) setEnabled(repair, false, "Stop the engine first.");
      else if (state.money() < repairCost) setEnabled(repair, false, `Not enough money (${Fmt.money(repairCost)}).`);
      const rebuild = button(rebuildCost > 0 ? "Rebuild " + Fmt.money(rebuildCost) : "Rebuild (no wear)", () => ctx.request("Rebuild"), "secondary", { name: "Rebuild" });
      if (rebuildCost <= 0) setEnabled(rebuild, false, "The engine is not worn.");
      else if (running) setEnabled(rebuild, false, "Stop the engine first.");
      else if (state.money() < rebuildCost) setEnabled(rebuild, false, `Not enough money (${Fmt.money(rebuildCost)}).`);
      cond.appendChild(buttonRow([repair, rebuild]));
      if (running) cond.appendChild(muted("Stop the engine before repairing it."));
    }
    body.appendChild(cond);
  };

  const panel: Panel = {
    id: "engine",
    title: "Engine",
    el: root,
    refresh,
    step: () => {
      const t = state.telemetry();
      const running = t !== undefined && (t.running || t.cranking);
      // Start/stop flips the main button and the repair rules: rebuild then.
      if (wasRunning !== undefined && running !== wasRunning) {
        refresh();
        return;
      }
      if (statusEl) {
        const [text, color] = statusText(t);
        statusEl.textContent = text;
        statusEl.style.color = color;
      }
      const info = focusedBuild(state);
      if (t && info) {
        for (const [name, value] of readings(t, ctx.units(), info.engine.fuel === "Diesel")) {
          const el = readingValues.get(name);
          if (el) el.textContent = value;
        }
      }
    },
    watches: set("builds", "activeBuild", "engine", "money", "jobs", "focus", "settings", "dyno"),
  };
  return panel;
}
