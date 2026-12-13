// ECU tuning. Every control writes the active tune slot through the game
// (Ecu.applyPatch validates it) and the simulation, dyno and sound all use
// the result. Settings unlock with the ECU tier. Includes the RPM x load
// ignition and mixture maps, the boost-by-RPM and diesel fuel tables, the
// tune advisor's warnings and suggestions, and a comparison with the tune
// used on the last dyno run.

import type { EngineDef } from "../../data/engines";
import type { Build } from "../../game/profile";
import type { Spec } from "../../sim/buildModel";
import * as Combustion from "../../sim/combustion";
import * as Ecu from "../../sim/ecu";
import * as TuneAdvisor from "../../sim/tuneAdvisor";
import * as Units from "../../util/units";
import { button, buttonRow, caption, card, choice, clear, empty, h, label, muted, pill, setEnabled, slider, stat, textbox, toggle } from "../dom";
import * as Fmt from "../fmt";
import { MapEditor, type MapOptions, locate } from "../mapEditor";
import { type Ctx, type Panel, activeBuild, ecuTier, partName, set } from "../panel";
import { blend, colors, statusColor } from "../theme";

export const SECTIONS = ["Basics", "Launch", "Boost", "Maps", "Advice", "Compare"] as const;
export type Section = (typeof SECTIONS)[number];

export interface Setting {
  key: string;
  section: Section;
  kind: "slider" | "toggle" | "choice";
  step?: number;
  format?: (v: number, units: Fmt.UnitSystem) => string;
  options?: { value: string; text: string }[];
  turbo?: boolean;
  gasOnly?: boolean;
  variableCam?: boolean;
  help: string;
}

const rpmText = (v: number): string => Fmt.rpm(v);

export const SETTINGS: Setting[] = [
  {
    key: "fuelType",
    section: "Basics",
    kind: "choice",
    help: "Higher octane resists knock (more timing and boost). E85 cools the charge but needs about 30% more fuel: fit bigger injectors first.",
  },
  { key: "revLimit", section: "Basics", kind: "slider", step: 100, format: rpmText, help: "Where the limiter cuts. Past the valve-float, rod or seal limits the engine takes damage." },
  { key: "idleRpm", section: "Basics", kind: "slider", step: 25, format: rpmText, help: "Target idle speed. Aggressive cams idle more smoothly a little higher." },
  { key: "throttleResponse", section: "Basics", kind: "slider", step: 0.05, format: (v) => Fmt.percent(v), help: "How fast the electronic throttle follows the pedal." },
  {
    key: "fuelTrim",
    section: "Basics",
    kind: "slider",
    step: 0.5,
    format: (v) => `${v >= 0 ? "+" : ""}${v.toFixed(1)}%`,
    help: "Adds or removes fuel everywhere. Richer runs cooler and safer; leaner makes more power until it knocks or burns.",
  },
  {
    key: "timingOffset",
    section: "Basics",
    kind: "slider",
    step: 0.5,
    format: (v) => `${v >= 0 ? "+" : ""}${v.toFixed(1)}°`,
    help: "Shifts the whole ignition map. More advance makes torque up to best-torque timing, then knock.",
  },
  { key: "knockControl", section: "Basics", kind: "toggle", gasOnly: true, help: "Pulls timing when knock is detected. Turning it off risks pistons and head gaskets." },
  { key: "decelFuelCut", section: "Basics", kind: "toggle", help: "Cuts fuel when you lift off. Off keeps fuel flowing for overrun crackle." },
  {
    key: "overrunPops",
    section: "Basics",
    kind: "slider",
    step: 0.05,
    gasOnly: true,
    format: (v) => Fmt.percent(v),
    help: "Retarded spark and extra fuel on lift-off to burn fuel in the exhaust: pops and bangs, more exhaust heat.",
  },
  { key: "camCrossover", section: "Basics", kind: "slider", step: 50, variableCam: true, format: rpmText, help: "RPM where the variable cam switches to its high-lift profile." },
  {
    key: "limiterType",
    section: "Launch",
    kind: "choice",
    options: [
      { value: "FuelCut", text: "Fuel cut" },
      { value: "IgnitionCut", text: "Ignition cut" },
      { value: "Soft", text: "Soft" },
    ],
    help: "Fuel cut is gentle; ignition cut bangs and heats the exhaust; soft cut retards timing before cutting.",
  },
  { key: "launchEnabled", section: "Launch", kind: "toggle", help: "Two-step: holding launch (Space / gamepad X / the LAUNCH button) caps RPM at the launch RPM so boost can build." },
  { key: "launchRpm", section: "Launch", kind: "slider", step: 100, format: rpmText, help: "RPM the two-step holds." },
  {
    key: "launchRetard",
    section: "Launch",
    kind: "slider",
    step: 1,
    format: (v) => `${Math.round(v)}°`,
    help: "Timing pulled on the two-step. More retard = hotter exhaust, faster spool, bigger flames.",
  },
  {
    key: "launchCut",
    section: "Launch",
    kind: "choice",
    options: [
      { value: "Ignition", text: "Ignition" },
      { value: "Fuel", text: "Fuel" },
    ],
    help: "Ignition-cut two-step fires unburnt fuel into the exhaust (flames); fuel cut is quiet.",
  },
  { key: "antiLag", section: "Launch", kind: "toggle", turbo: true, gasOnly: true, help: "Keeps the turbo spinning off throttle by burning fuel in the manifold. Fast spool, brutal on the turbo." },
  { key: "boostOffset", section: "Boost", kind: "slider", step: 1, turbo: true, format: (v, u) => Fmt.boost(v, u), help: "Boost added on top of the wastegate spring or the boost table." },
  { key: "overboostProtection", section: "Boost", kind: "toggle", turbo: true, help: "Cuts fuel if boost overshoots the limit (creep, spikes)." },
  { key: "overboostLimit", section: "Boost", kind: "slider", step: 5, turbo: true, format: (v, u) => Fmt.boost(v, u), help: "Boost at which the protection cuts." },
];

/** Lowest ECU tier that can change a setting (undefined: none). */
export function requiredTier(key: string): number | undefined {
  for (let tier = 0; tier <= 3; tier++) if (Ecu.CAPABILITIES[tier]?.has(key as Ecu.Capability)) return tier;
  return undefined;
}

/** Settings that apply to an engine / spec. */
export function applicable(engine: EngineDef, spec: Spec | undefined): Setting[] {
  const diesel = engine.fuel === "Diesel";
  return SETTINGS.filter((s) => !(s.turbo && !spec?.isTurbo) && !(s.gasOnly && diesel) && !(s.variableCam && !engine.variableCam));
}

/** Slider range for a setting at an ECU tier. */
export function range(engine: EngineDef, tier: number, key: string): [number, number] {
  const lim = (Ecu.limits(engine) as Record<string, [number, number]>)[key] ?? [0, 1];
  let [lo, hi] = lim;
  if (key === "revLimit") hi = Math.min(hi, Ecu.maxRevLimit(engine, tier));
  else if (key === "timingOffset" && tier === 1) [lo, hi] = [-6, 4];
  else if (key === "boostOffset" && tier === 1) [lo, hi] = [0, 60];
  return [lo, Math.max(lo, hi)];
}

export function fuelOptions(engine: EngineDef): { value: string; text: string }[] {
  const order = engine.fuel === "Diesel" ? Combustion.DIESEL_FUEL_ORDER : Combustion.GAS_FUEL_ORDER;
  return order.filter((id) => Combustion.FUELS[id]).map((id) => ({ value: id, text: Combustion.FUELS[id].name }));
}

type MapName = "ignition" | "afr" | "boost" | "dieselFuel";

export function create(ctx: Ctx): Panel {
  const header = h("div", { class: "panel-header", name: "Header" });
  const body = h("div", { class: "panel-body", name: "Body" });
  const root = h("div", { class: "panel panel-tune", name: "tune" }, header, body);
  const state = ctx.state;
  let section: Section = "Basics";
  let mapName: MapName = "ignition";
  let editor: MapEditor | undefined;
  const selections = new Map<MapName, Set<string>>();
  let confirmReset = false;

  const patch = (p: Record<string, unknown>): boolean => ctx.request("TunePatch", { patch: p }).ok;

  const lockReason = (): string | undefined => {
    if (state.visiting()) return "Visitor builds cannot be retuned. Go back to your stand (or copy the visitor's tune to your build).";
    if (state.dyno?.active && !state.dyno.visitor) return "Tune changes are locked during a dyno run.";
    return undefined;
  };

  const settingRow = (engine: EngineDef, tier: number, tune: Ecu.Tune, setting: Setting): HTMLElement => {
    const el = card({ name: `Setting_${setting.key}` });
    const need = requiredTier(setting.key);
    const locked = lockReason();
    const allowed = need !== undefined && tier >= need && !locked;
    const reason = locked ?? `Needs a ${need !== undefined ? Ecu.TIER_NAMES[need] : "different"} ECU or better.`;
    const name = TuneAdvisor.SCALAR_LABELS[setting.key] ?? setting.key;
    const value = (tune as unknown as Record<string, unknown>)[setting.key];
    if (setting.kind === "slider") {
      const [lo, hi] = range(engine, tier, setting.key);
      const units = ctx.units();
      const format = setting.format;
      const s = slider(name, lo, hi, setting.step ?? 1, typeof value === "number" ? value : lo, (v) => (format ? format(v, units) : String(v)), (v, final) => {
        if (final && !patch({ kind: "set", key: setting.key, value: v })) panel.refresh();
      }, "Control");
      if (!allowed) s.setEnabled(false, reason);
      el.appendChild(s.el);
    } else if (setting.kind === "toggle") {
      const t = toggle(name, value === true, (on) => {
        if (!patch({ kind: "set", key: setting.key, value: on })) panel.refresh();
      }, "Control");
      if (!allowed) t.setEnabled(false, reason);
      el.appendChild(t.el);
    } else {
      el.appendChild(label(name, colors.muted, "small"));
      let options = setting.options ?? fuelOptions(engine);
      if (setting.key === "launchCut" && tier < 2) options = options.map((o) => (o.value === "Ignition" ? { ...o, text: "Ignition (standalone ECU)" } : o));
      const c = choice(options, String(value), (v) => {
        if (!patch({ kind: "set", key: setting.key, value: v })) panel.refresh();
      }, "Control");
      if (!allowed) c.setEnabled(false, reason);
      el.appendChild(c.el);
    }
    el.appendChild(muted(setting.help));
    if (need === undefined || tier < need) el.appendChild(label(reason, colors.warn, "small"));
    return el;
  };

  const rpmLabels = (tune: Ecu.Tune): string[] => tune.rpmAxis.map((rpm) => (rpm / 1000).toFixed(1));

  const mapsSection = (engine: EngineDef, spec: Spec | undefined, tier: number, tune: Ecu.Tune, findings: TuneAdvisor.Finding[]): void => {
    const diesel = engine.fuel === "Diesel";
    const lim = Ecu.limits(engine);
    const locked = lockReason();
    const allowed = tier >= 2 && !locked;
    if (tier < 2) body.appendChild(empty("Map editing needs a Standalone or Race ECU. Fit one in the ECU slot to edit timing and mixture cell by cell."));
    const options: { value: MapName; text: string }[] = [
      { value: "ignition", text: diesel ? "Injection timing" : "Ignition" },
      { value: "afr", text: "Mixture (λ)" },
    ];
    if (spec?.isTurbo) options.push({ value: "boost", text: "Boost" });
    if (diesel) options.push({ value: "dieselFuel", text: "Fuel delivery" });
    if (!options.some((o) => o.value === mapName)) mapName = "ignition";
    body.appendChild(
      choice(options, mapName, (v) => {
        mapName = v;
        panel.refresh();
      }, "Maps").el,
    );
    const units = ctx.units();
    const loadLabels = tune.loadAxis.map((load) => (diesel ? Fmt.percent(load) : load.toFixed(2)));
    let opts: MapOptions;
    if (mapName === "ignition" || mapName === "afr") {
      const name = mapName;
      const l = name === "ignition" ? lim.ignitionCell : lim.afrCell;
      const map = tune[name];
      opts = {
        rows: Ecu.LOAD_POINTS,
        cols: Ecu.RPM_POINTS,
        rowLabels: loadLabels,
        colLabels: rpmLabels(tune),
        get: (r, c) => map[r][c],
        min: l[0],
        max: l[1],
        fine: name === "ignition" ? 0.5 : 0.01,
        coarse: name === "ignition" ? 2 : 0.05,
        format: (v) => (name === "ignition" ? v.toFixed(1) : v.toFixed(2)),
        color: (v) => {
          const f = (v - l[0]) / Math.max(l[1] - l[0], 1e-9);
          return name === "afr" ? blend("#508cff", "#ff6e50", f) : blend("#5aa0ff", "#ff9628", f);
        },
        apply: (cells) => {
          patch({ kind: "cells", map: name, cells });
          panel.refresh();
        },
      };
    } else {
      const name = mapName;
      const l = name === "boost" ? lim.boostCell : lim.dieselFuelCell;
      const row = tune[name];
      opts = {
        rows: 1,
        cols: Ecu.RPM_POINTS,
        rowLabels: [""],
        colLabels: rpmLabels(tune),
        get: (_r, c) => row[c],
        min: l[0],
        max: l[1],
        fine: name === "boost" ? 2 : 0.01,
        coarse: name === "boost" ? 10 : 0.05,
        format: (v) => (name === "boost" ? String(Math.round(v)) : v.toFixed(2)),
        color: (v) => blend("#5aa0ff", "#be78ff", (v - l[0]) / Math.max(l[1] - l[0], 1e-9)),
        apply: (cells) => {
          const values = row.slice();
          for (const [, c, v] of cells) values[c] = v;
          patch({ kind: "row", map: name, values });
          panel.refresh();
        },
      };
    }
    opts.enabled = allowed;
    opts.lockedReason = locked ?? "Map editing needs a Standalone or Race ECU.";
    let selection = selections.get(mapName);
    if (!selection) {
      selection = new Set();
      selections.set(mapName, selection);
    }
    opts.selection = selection;
    const ed = new MapEditor(opts);
    body.appendChild(ed.el);
    editor = ed;
    const flagged: [number, number][] = [];
    for (const finding of findings) if (finding.map === mapName && finding.cells) flagged.push(...finding.cells);
    ed.setFlagged(flagged);
    const legend =
      mapName === "ignition"
        ? `Degrees before top dead centre. Columns: RPM (×1000). Rows: ${diesel ? "fuel demand." : "manifold pressure ratio (1.00 = atmospheric)."}`
        : mapName === "afr"
          ? "Lambda target (1.00 = stoichiometric; lower is richer). Red outlines: cells the advisor flags."
          : mapName === "boost"
            ? `Boost target by RPM in kPa above atmospheric (${Fmt.boost(100, units)} = 100 kPa).`
            : "Fuel delivery limit by RPM (fraction of full rack).";
    body.appendChild(muted(legend));
    body.appendChild(muted("Click or drag across cells to select them, then nudge them (or press + / − on a cell; Shift for the coarse step). The ring shows where the engine is running now."));
  };

  const adviceSection = (findings: TuneAdvisor.Finding[]): void => {
    if (findings.length === 0) body.appendChild(label("✓ No problems found with this tune for the current parts.", colors.good));
    for (const finding of findings) {
      const el = card({ name: `Finding_${finding.code}` }, pill(finding.level, statusColor(finding.level)), label(finding.text, undefined, "small"));
      if (finding.map && finding.cells) {
        const map = finding.map;
        el.appendChild(
          buttonRow([
            button(
              "Show cells",
              () => {
                section = "Maps";
                mapName = map;
                const sel = new Set(finding.cells?.map(([r, c]) => `${r},${c}`));
                selections.set(map, sel);
                panel.refresh();
              },
              "ghost",
            ),
          ]),
        );
      }
      body.appendChild(el);
    }
  };

  const compareSection = (build: Build, tune: Ecu.Tune): void => {
    const previous = build.lastRunTune;
    if (!previous) {
      body.appendChild(empty("Run the dyno to compare: the tune used for the last run is kept here."));
      return;
    }
    const diff = TuneAdvisor.diff(previous, tune);
    const el = card({ name: "Diff" }, caption("CHANGES SINCE THE LAST DYNO RUN"));
    if (diff.changed === 0) el.appendChild(muted("Nothing changed."));
    for (const change of diff.scalars) el.appendChild(stat(change.label, `${String(change.from)} → ${String(change.to)}`, colors.accent));
    if (diff.ignitionCells > 0) el.appendChild(stat("Ignition map", `${diff.ignitionCells} cells (max ${diff.ignitionMaxDelta >= 0 ? "+" : ""}${diff.ignitionMaxDelta.toFixed(1)}°)`));
    if (diff.afrCells > 0) el.appendChild(stat("Mixture map", `${diff.afrCells} cells (max ${diff.afrMaxDelta >= 0 ? "+" : ""}${diff.afrMaxDelta.toFixed(2)} λ)`));
    if (diff.boostCells > 0) el.appendChild(stat("Boost table", `${diff.boostCells} cells`));
    if (diff.dieselFuelCells > 0) el.appendChild(stat("Fuel table", `${diff.dieselFuelCells} cells`));
    body.appendChild(el);
    const results = build.results;
    if (results.length >= 1) {
      const runs = card({ name: "Results" }, caption("LAST RUNS"), stat("Last run", Fmt.power(results[0].peakHp, ctx.units())));
      const before = results[1];
      if (before) {
        const delta = results[0].peakHp - before.peakHp;
        runs.appendChild(stat("Run before", Fmt.power(before.peakHp, ctx.units())));
        runs.appendChild(stat("Change", `${delta >= 0 ? "+" : ""}${delta.toFixed(1)} hp`, delta >= 0 ? colors.good : colors.danger));
      }
      body.appendChild(runs);
    }
  };

  const refresh = (): void => {
    clear(header);
    clear(body);
    editor = undefined;
    const info = activeBuild(state);
    if (!info) {
      body.appendChild(empty("Select or create a build first.", "Builds", () => ctx.open("builds")));
      return;
    }
    const { build, engine, spec } = info;
    const tier = ecuTier(build);
    const slot = build.activeTune;
    const tune = build.tunes[slot];
    if (!tune) {
      body.appendChild(empty("This build has no tune data."));
      return;
    }
    // Header: ECU, tune slots, sections.
    header.appendChild(muted(`${Ecu.TIER_NAMES[tier] ?? "?"} ECU  ·  ${partName(build.installed.ECU)}  ·  ${build.name}`));
    const slots = choice(
      build.tunes.map((_, i) => ({ value: i, text: build.tuneNames[i] ?? `Tune ${i + 1}` })),
      slot,
      (v) => {
        if (!ctx.request("SelectTune", { slot: v }).ok) panel.refresh();
      },
      "Slots",
    );
    const locked = lockReason();
    if (locked) slots.setEnabled(false, locked);
    header.appendChild(slots.el);
    if (section === "Boost" && !spec?.isTurbo) section = "Basics";
    header.appendChild(
      choice(
        SECTIONS.filter((s) => s !== "Boost" || spec?.isTurbo).map((s) => ({ value: s, text: s })),
        section,
        (v) => {
          section = v;
          panel.refresh();
          body.scrollTop = 0;
        },
        "Sections",
      ).el,
    );
    if (locked) header.appendChild(label(locked, colors.warn, "small"));

    const findings = spec ? TuneAdvisor.analyze(spec, tune) : [];
    if (section === "Maps") mapsSection(engine, spec, tier, tune, findings);
    else if (section === "Advice") adviceSection(findings);
    else if (section === "Compare") compareSection(build, tune);
    else {
      const dangers = findings.filter((f) => f.level === "Danger").length;
      if (section === "Basics" && dangers > 0) {
        body.appendChild(
          button(
            `⚠ ${dangers} serious issue(s): see Advice`,
            () => {
              section = "Advice";
              panel.refresh();
            },
            "danger",
            { name: "Dangers", class: "wide" },
          ),
        );
      }
      if (tier === 0) body.appendChild(muted("The factory ECU only lets you choose the fuel. Fit a Piggyback, Standalone or Race ECU in the Parts tab to unlock tuning."));
      for (const setting of applicable(engine, spec)) if (setting.section === section) body.appendChild(settingRow(engine, tier, tune, setting));
    }

    // Slot management.
    const manage = card({ name: "Manage" }, caption("TUNE SLOT"));
    manage.appendChild(
      textbox(build.tuneNames[slot] ?? "", "Slot name", (text) => {
        const name = text.trim();
        if (name.length > 0 && name !== build.tuneNames[slot]) ctx.request("RenameTune", { slot, name });
      }, "TuneName"),
    );
    const buttons: HTMLButtonElement[] = [];
    build.tunes.forEach((_, i) => {
      if (i === slot) return;
      const b = button(`Copy to ${build.tuneNames[i] ?? i + 1}`, () => ctx.request("CopyTune", { from: slot, to: i }), "secondary", { name: `CopyTo${i}` });
      if (locked) setEnabled(b, false, locked);
      buttons.push(b);
    });
    const reset = button(
      confirmReset ? "Confirm reset" : "Reset to factory",
      () => {
        if (confirmReset) {
          confirmReset = false;
          ctx.request("ResetTune");
          panel.refresh();
        } else {
          confirmReset = true;
          panel.refresh();
        }
      },
      "danger",
      { name: "Reset" },
    );
    if (locked) setEnabled(reset, false, locked);
    buttons.push(reset);
    if (state.visiting() && ctx.game.visitor && ctx.game.visitor.build.engineId === build.engineId) {
      buttons.push(button("Copy visitor's tune here", () => ctx.request("CopyVisitorTune"), "secondary", { name: "CopyVisitor" }));
    }
    manage.appendChild(buttonRow(buttons));
    if (confirmReset) manage.appendChild(muted("Resets this slot to the factory calibration (the fuel choice is kept)."));
    body.appendChild(manage);
  };

  const panel: Panel = {
    id: "tune",
    title: "ECU tuning",
    el: root,
    refresh,
    step: () => {
      const ed = editor;
      if (!ed) return;
      const info = activeBuild(state);
      const t = state.visiting() ? undefined : state.telemetry();
      if (!info || !t || !t.running) {
        ed.setMarker(undefined, undefined);
        return;
      }
      const tune = info.build.tunes[info.build.activeTune];
      const col = locate(tune.rpmAxis, t.rpm);
      const load = info.engine.fuel === "Diesel" ? t.throttle : t.map / Units.P_ATM;
      const row = mapName === "boost" || mapName === "dieselFuel" ? 0 : locate(tune.loadAxis, load);
      ed.setMarker(row, col);
    },
    watches: set("builds", "activeBuild", "settings", "dyno", "focus"),
    closed: () => {
      confirmReset = false;
    },
  };
  return panel;
}
