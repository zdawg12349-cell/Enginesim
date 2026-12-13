// Engine shop: the 17 engines by category with their character, numbers,
// price and unlock requirements.

import { ENGINES, type EngineDef } from "../../data/engines";
import * as Progression from "../../data/progression";
import * as BuildModel from "../../sim/buildModel";
import { button, buttonRow, card, choice, clear, heading, label, muted, pill, pills, setEnabled, stat } from "../dom";
import * as Fmt from "../fmt";
import { type Ctx, type Panel, scrolling, set } from "../panel";
import { colors } from "../theme";

export const CATEGORIES = ["Gasoline", "Diesel", "Special"] as const;

const ASPIRATION: Record<string, string> = {
  NA: "Naturally aspirated",
  Single: "Single turbo",
  Twin: "Twin turbo",
  Compound: "Compound turbo",
};

/** Summary numbers of an engine with its factory parts. */
export function facts(engine: EngineDef): [string, string][] {
  const spec = BuildModel.derive(engine.id, engine.stock);
  let layout: string;
  if (engine.architecture === "Rotary") layout = `${engine.rotors ?? engine.cylinders}-rotor Wankel`;
  else if (engine.architecture === "Boxer") layout = `Flat-${engine.cylinders}`;
  else if (engine.architecture === "V") layout = `${engine.bankAngle || 90}° V${engine.cylinders}`;
  else layout = `Inline-${engine.cylinders}`;
  return [
    ["Layout", layout],
    ["Displacement", Fmt.displacement(spec.displayDisplacement)],
    ["Aspiration", ASPIRATION[spec.turboConfig] ?? spec.turboConfig],
    ["Fuel", engine.fuel],
    ["Compression", `${engine.compression.toFixed(1)}:1`],
    ["Idle / redline", `${Fmt.thousands(engine.idleRpm)} / ${Fmt.rpm(engine.redline)}`],
  ];
}

export function create(ctx: Ctx): Panel {
  const { root, body } = scrolling("engines");
  const state = ctx.state;
  let category: string = "Gasoline";
  const expanded = new Set<string>();
  const factCache = new Map<string, [string, string][]>();

  const engineCard = (engine: EngineDef): HTMLElement => {
    const el = card({ name: engine.id }, heading(engine.name), muted(engine.tagline ?? ""));
    const owned = state.ownsEngine(engine.id);
    const [unlocked, why] = Progression.engineUnlocked(state.profile, engine);
    el.appendChild(
      pills(
        owned ? pill("Owned", colors.good) : !unlocked ? pill("Locked", colors.faint) : null,
        pill(engine.price > 0 ? Fmt.money(engine.price) : "Free", colors.accent),
        pill(engine.fuel, engine.fuel === "Diesel" ? colors.info : colors.warn),
      ),
    );
    if (expanded.has(engine.id)) {
      el.appendChild(label(engine.description ?? "", colors.muted, "small"));
      let list = factCache.get(engine.id);
      if (!list) {
        list = facts(engine);
        factCache.set(engine.id, list);
      }
      for (const [name, value] of list) el.appendChild(stat(name, value));
    }
    if (!unlocked && !owned && why) el.appendChild(label(why, colors.warn, "small"));
    const buttons: HTMLElement[] = [
      button(
        expanded.has(engine.id) ? "Less" : "Details",
        () => {
          if (expanded.has(engine.id)) expanded.delete(engine.id);
          else expanded.add(engine.id);
          panel.refresh();
        },
        "ghost",
        { name: "Details" },
      ),
    ];
    if (owned) {
      const build = button(
        "New build",
        () => {
          if (ctx.request("NewBuild", { engineId: engine.id }).ok) ctx.open("checklist");
        },
        "primary",
        { name: "NewBuild" },
      );
      const allowed = ctx.game.workAllowed();
      if (state.buildList().length >= Progression.MAX_BUILDS) setEnabled(build, false, "Build limit reached.");
      else if (!allowed[0]) setEnabled(build, false, allowed[1]);
      else if (state.busy()) setEnabled(build, false, "Wait for the installation work to finish.");
      buttons.push(build);
    } else {
      const buy = button(
        state.unlimitedMoney() ? "Get (free)" : "Buy " + Fmt.money(engine.price),
        () => {
          const before = state.activeBuild()?.id;
          if (ctx.request("BuyEngine", { engineId: engine.id }).ok) {
            // The new engine goes onto the stand when it is free.
            if (state.activeBuild()?.id !== before) ctx.open("checklist");
          }
        },
        "primary",
        { name: "Buy" },
      );
      if (!unlocked) setEnabled(buy, false, why);
      else if (state.money() < engine.price) setEnabled(buy, false, `Not enough money (${Fmt.money(engine.price)}).`);
      buttons.push(buy);
    }
    el.appendChild(buttonRow(buttons));
    return el;
  };

  const refresh = (): void => {
    clear(body);
    const tabs = choice(
      CATEGORIES.map((c) => ({ value: c as string, text: c })),
      category,
      (v) => {
        category = v;
        panel.refresh();
      },
      "Tabs",
    );
    body.appendChild(tabs.el);
    body.appendChild(muted("Buying an engine includes its factory parts and puts it on the stand as a new build (when the stand is free)."));
    for (const engine of ENGINES) if (engine.category === category) body.appendChild(engineCard(engine));
  };

  const panel: Panel = {
    id: "engines",
    title: "Engines",
    el: root,
    refresh,
    watches: set("money", "ownedEngines", "stats", "builds", "buildOrder", "jobs", "engine"),
  };
  return panel;
}
