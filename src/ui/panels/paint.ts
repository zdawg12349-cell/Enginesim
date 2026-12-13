// Paint: colour and finish per engine zone (previewed live on the engine
// before you pay), and your bay's floor, back wall and lighting.

import * as Progression from "../../data/progression";
import type { Build } from "../../game/profile";
import { button, buttonRow, caption, card, choice, clear, empty, h, hooks, label, muted, setEnabled } from "../dom";
import * as Fmt from "../fmt";
import { type Ctx, type Panel, scrolling, set } from "../panel";
import { rgbHex } from "../theme";

export const ZONE_NAMES: Record<string, string> = {
  Block: "Block",
  Head: "Cylinder head",
  ValveCover: "Valve / cam cover",
  Intake: "Intake",
  Turbo: "Turbo & intercooler",
};

export function create(ctx: Ctx): Panel {
  const { root, body } = scrolling("paint");
  const state = ctx.state;
  let tab: "Engine" | "Bay" = "Engine";
  let zone = Progression.PAINT_ZONES[0];
  let color: string | undefined;
  let finish: string | undefined;

  const view = () => ctx.app.stage?.view;

  /** Shows the selection on the engine without buying it. */
  const preview = (build: Build): void => {
    const v = view();
    if (!v || state.visiting()) return;
    const paint = { ...build.paint };
    if (color && finish) paint[zone] = { color, finish };
    v.setPaint(paint);
  };

  const restore = (): void => {
    const v = view();
    const build = state.focusedBuild();
    if (v && build) v.setPaint(build.paint);
  };

  const engineTab = (build: Build): void => {
    const current = build.paint[zone];
    color = color ?? current?.color ?? "Natural";
    finish = finish ?? current?.finish ?? "Gloss";
    body.appendChild(
      choice(
        Progression.PAINT_ZONES.map((z) => ({ value: z, text: ZONE_NAMES[z] ?? z })),
        zone,
        (v) => {
          zone = v;
          const c = build.paint[zone];
          color = c?.color ?? "Natural";
          finish = c?.finish ?? "Gloss";
          panel.refresh();
        },
        "Zones",
      ).el,
    );
    const swatches = h("div", { class: "swatches", name: "Swatches", attrs: { role: "radiogroup", "aria-label": "Colour" } });
    for (const entry of Progression.PAINT_COLORS) {
      const selected = entry.id === color;
      const swatch = h("button", {
        class: "swatch-button" + (selected ? " on" : ""),
        name: `Color_${entry.id}`,
        title: entry.name,
        style: { background: rgbHex(entry.rgb) },
        attrs: { type: "button", role: "radio", "aria-checked": selected ? "true" : "false", "aria-label": entry.name },
      });
      swatch.addEventListener("click", () => {
        hooks.sound("click");
        color = entry.id;
        preview(build);
        panel.refresh();
      });
      swatches.appendChild(swatch);
    }
    body.appendChild(swatches);
    body.appendChild(label(Progression.PAINT_BY_ID[color]?.name ?? "", undefined, "strong"));
    body.appendChild(
      choice(
        Progression.PAINT_FINISHES.map((f) => ({ value: f, text: f })),
        finish,
        (v) => {
          finish = v;
          preview(build);
          panel.refresh();
        },
        "Finishes",
      ).el,
    );
    const same = current !== undefined && current.color === color && current.finish === finish;
    const unpainted = current === undefined && color === "Natural" && finish === "Gloss";
    const apply = button(
      same ? "Already applied" : "Paint " + Fmt.money(Progression.PAINT_PRICE),
      () => {
        const r = ctx.request("Paint", { zone, color, finish });
        if (r.ok) ctx.game.notify("Purchase", `Painted the ${(ZONE_NAMES[zone] ?? zone).toLowerCase()} ${Progression.PAINT_BY_ID[color ?? ""]?.name ?? color} (${finish}) for ${Fmt.money(Progression.PAINT_PRICE)}.`);
        else restore();
      },
      "primary",
      { name: "Apply" },
    );
    if (same || unpainted) setEnabled(apply, false, "No change.");
    else if (state.money() < Progression.PAINT_PRICE) setEnabled(apply, false, "Not enough money.");
    body.appendChild(buttonRow([apply]));
    body.appendChild(muted(`The engine shows your choice as a preview until you leave this tab. Parts painted: ${ZONE_NAMES[zone] ?? zone}.`));
    preview(build);
  };

  const bayTab = (): void => {
    const workshop = state.profile.workshop;
    for (const key of Progression.WORKSHOP_KEYS) {
      const el = card({ name: `Bay_${key}` }, caption((Progression.WORKSHOP_LABELS as Record<string, string>)[key] ?? key));
      for (const option of Progression.WORKSHOP[key as Progression.WorkshopKey]) {
        const selected = (workshop as unknown as Record<string, string>)[key] === option.id;
        const price = Progression.workshopPrice(workshop, key, option.id);
        const priceText = price > 0 ? Fmt.money(price) : option.price > 0 ? "owned" : "free";
        const b = button(
          `${selected ? "● " : "○ "}${option.name}  ·  ${priceText}`,
          () => ctx.request("SetWorkshop", { key, value: option.id }),
          selected ? "primary" : "ghost",
          { name: `Option_${option.id}`, class: "wide left" },
        );
        b.style.setProperty("--swatch", rgbHex(option.rgb));
        b.classList.add("with-swatch");
        if (selected) setEnabled(b, false, "Already selected.");
        else if (state.money() < price) setEnabled(b, false, `Not enough money (${Fmt.money(price)}).`);
        el.appendChild(b);
      }
      body.appendChild(el);
    }
    body.appendChild(muted("Each option is bought once; switching back to it later is free. The bay's look is saved with your profile."));
  };

  const refresh = (): void => {
    clear(body);
    body.appendChild(
      choice(
        [
          { value: "Engine" as const, text: "Engine paint" },
          { value: "Bay" as const, text: "Bay" },
        ],
        tab,
        (v) => {
          tab = v;
          if (tab !== "Engine") restore();
          panel.refresh();
        },
        "Tabs",
      ).el,
    );
    if (tab === "Bay") {
      bayTab();
      return;
    }
    if (state.visiting()) {
      body.appendChild(empty("You are looking at a visitor's build. Go back to your own stand to paint your engine.", "My stand", () => ctx.request("Focus", { focus: "own" })));
      return;
    }
    const build = state.activeBuild();
    if (!build) {
      body.appendChild(empty("Select or create a build first.", "Builds", () => ctx.open("builds")));
      return;
    }
    engineTab(build);
  };

  const panel: Panel = {
    id: "paint",
    title: "Paint & bay",
    el: root,
    refresh,
    watches: set("builds", "activeBuild", "money", "workshop", "focus"),
    opened: () => {
      color = undefined;
      finish = undefined;
    },
    closed: () => {
      color = undefined;
      finish = undefined;
      restore();
    },
  };
  return panel;
}
