// Parts: browse a slot's options with their real trade-offs, see why a part
// does not fit, preview it as a ghost on the engine, buy, install and
// remove. Installs are queued jobs played out by the install animation.

import type { EngineDef } from "../../data/engines";
import type { PartDef } from "../../data/parts";
import { SLOTS, SLOT_BY_KEY, slotDisplayName } from "../../data/slots";
import type { Build } from "../../game/profile";
import * as Compat from "../../sim/compatibility";
import type { UiState } from "../state";
import { button, buttonRow, card, clear, empty, h, heading, label, muted, pill, pills, setEnabled, stat } from "../dom";
import * as Fmt from "../fmt";
import { type Ctx, type Panel, activeBuild, partName, projected as projectedOf, scrolling, set } from "../panel";
import { colors, statusColor } from "../theme";

export const TIER_NAMES: Record<number, string> = { 1: "Stock", 2: "Street", 3: "Sport", 4: "Race", 5: "Extreme" };

const PREVIEW_OK: [number, number, number] = [0.3, 0.64, 1];
const PREVIEW_BAD: [number, number, number] = [0.94, 0.3, 0.3];

export interface PartInfo {
  fits: boolean;
  reason?: string;
  /** Fitted once the queued jobs finish. */
  installed: boolean;
  owned: boolean;
  price: number;
  action: "none" | "install" | "buyInstall";
  actionText: string;
  removable: boolean;
  removeReason?: string;
  /** A queued job changes this part. */
  pending?: string;
}

/** What a part card shows and allows. */
export function describe(state: UiState, engine: EngineDef, build: Build, projected: Record<string, string>, slot: string, part: PartDef): PartInfo {
  const installed = projected[slot] === part.id;
  const [fits, reason] = Compat.checkInstall(engine, projected, slot, part.id);
  const price = state.partPrice(part.id, engine.id);
  const owned = !state.needsPurchase(part.id, engine.id);
  const out: PartInfo = { fits, reason, installed, owned, price, action: "none", actionText: "", removable: false };
  const fitted = build.installed[slot] === part.id;
  if (installed && !fitted) out.pending = "Install queued";
  else if (fitted && !installed) out.pending = "Removal queued";
  if (installed) {
    const [ok, why] = Compat.checkRemove(engine, projected, slot);
    out.removable = ok;
    out.removeReason = why;
  } else if (fits) {
    if (owned) {
      out.action = "install";
      out.actionText = projected[slot] ? "Swap in" : "Install";
    } else {
      out.action = "buyInstall";
      out.actionText = state.unlimitedMoney() ? "Install (free)" : "Buy & install " + Fmt.money(price);
      if (state.money() < price) {
        out.fits = false;
        out.reason = `Not enough money (${Fmt.money(price)}).`;
      }
    }
  }
  return out;
}

export function create(ctx: Ctx): Panel {
  const { root, body } = scrolling("parts");
  const state = ctx.state;
  let slotKey: string | undefined;
  let previewing: string | undefined;
  const expanded = new Set<string>();

  const view = () => ctx.app.stage?.view;

  const clearPreview = (): void => {
    const v = view();
    if (v) {
      v.clearGhost();
      v.setHighlight(undefined);
    }
    previewing = undefined;
  };

  const focusSlot = (slot: string | undefined): void => {
    if (state.visiting()) ctx.request("Focus", { focus: "own" });
    ctx.app.stage?.focusSlot(slot);
  };

  const preview = (slot: string, partId: string, ok: boolean): void => {
    previewing = partId;
    const v = view();
    if (v) {
      v.showGhost(slot, partId, ok);
      v.setHighlight(slot, ok ? PREVIEW_OK : PREVIEW_BAD);
    }
    focusSlot(slot);
  };

  const slotList = (engine: EngineDef, build: Build, projected: Record<string, string>): void => {
    const [done, total] = Compat.progress(engine, build.installed);
    body.appendChild(muted(`${done} / ${total} installed  ·  choose a slot (or click a part on the engine)`));
    let group = "";
    for (const slot of SLOTS) {
      if (slot.group !== group) {
        group = slot.group;
        body.appendChild(h("div", { class: "group-title", text: group.toUpperCase() }));
      }
      const [status, reason] = Compat.slotStatus(engine, projected, slot.key);
      const color = statusColor(status);
      const fitted = Object.prototype.hasOwnProperty.call(projected, slot.key) ? projected[slot.key] : undefined;
      body.appendChild(
        h(
          "button",
          {
            class: "slot-row",
            name: `Slot_${slot.key}`,
            style: { "--status": color },
            attrs: { type: "button" },
            on: {
              click: () => {
                ctx.sound("click");
                slotKey = slot.key;
                panel.refresh();
                body.scrollTop = 0;
                focusSlot(slot.key);
              },
            },
          },
          h("span", { class: "slot-text" }, h("span", { class: "slot-name", text: `${slot.index}. ${slotDisplayName(slot, engine)}` }), h("span", { class: "slot-detail", text: fitted ? partName(fitted) : reason ?? "Empty" })),
          pill(status === "NotRequired" ? "Not needed" : status, color),
        ),
      );
    }
  };

  const partCard = (engine: EngineDef, build: Build, projected: Record<string, string>, slot: string, part: PartDef): HTMLElement => {
    const info = describe(state, engine, build, projected, slot, part);
    const el = card({ name: `Part_${part.id}`, class: info.installed ? "card-good" : previewing === part.id ? "card-info" : "" }, heading(part.name));
    el.appendChild(
      pills(
        pill(TIER_NAMES[part.tier] ?? `Tier ${part.tier}`, colors.info),
        info.pending
          ? pill(info.pending, colors.warn)
          : info.installed
            ? pill("Installed", colors.good)
            : info.owned
              ? pill("Owned", colors.good)
              : pill(info.price > 0 ? Fmt.money(info.price) : "Free", colors.accent),
        part.fitment === "Universal" && pill("Universal", colors.faint),
      ),
    );
    el.appendChild(label(part.description, colors.muted, "small"));
    if (expanded.has(part.id) || info.installed) {
      for (const pro of part.pros) el.appendChild(label("+ " + pro, colors.good, "small"));
      for (const con of part.cons) el.appendChild(label("– " + con, colors.danger, "small"));
    }
    if (!info.installed && !info.fits && info.reason) el.appendChild(label("✕ " + info.reason, colors.danger, "small strong"));
    const buttons: HTMLElement[] = [];
    if (!info.installed && part.pros.length + part.cons.length > 0) {
      buttons.push(
        button(
          expanded.has(part.id) ? "Hide" : "Trade-offs",
          () => {
            if (expanded.has(part.id)) expanded.delete(part.id);
            else expanded.add(part.id);
            panel.refresh();
          },
          "ghost",
          { name: "TradeOffs" },
        ),
      );
    }
    if (!info.installed) {
      const previewButton = button(
        previewing === part.id ? "Hide preview" : "Preview",
        () => {
          if (previewing === part.id) clearPreview();
          else preview(slot, part.id, info.fits);
          panel.refresh();
        },
        "secondary",
        { name: "Preview" },
      );
      if (!ctx.app.stage) setEnabled(previewButton, false, "The 3D view is not available in this browser.");
      buttons.push(previewButton);
    }
    if (info.action !== "none") {
      const install = button(
        info.actionText,
        () => {
          if (ctx.request("Install", { slot, partId: part.id, autoBuy: info.action === "buyInstall" }).ok) clearPreview();
        },
        "primary",
        { name: "Install" },
      );
      if (!info.fits) setEnabled(install, false, info.reason);
      buttons.push(install);
      if (!info.owned && info.fits) {
        buttons.push(button("Buy only", () => ctx.request("BuyPart", { partId: part.id, engineId: engine.id }), "secondary", { name: "Buy" }));
      }
    }
    if (info.installed) {
      const remove = button("Remove", () => ctx.request("Remove", { slot }), "danger", { name: "Remove" });
      if (!info.removable) setEnabled(remove, false, info.removeReason);
      buttons.push(remove);
      if (!info.removable && info.removeReason) el.appendChild(muted(info.removeReason));
    }
    if (buttons.length > 0) el.appendChild(buttonRow(buttons));
    return el;
  };

  const slotView = (engine: EngineDef, build: Build, projected: Record<string, string>, key: string): void => {
    const slot = SLOT_BY_KEY[key];
    body.appendChild(
      button(
        "‹ All slots",
        () => {
          slotKey = undefined;
          clearPreview();
          ctx.app.stage?.focusSlot(undefined);
          panel.refresh();
        },
        "ghost",
        { name: "Back" },
      ),
    );
    body.appendChild(heading(slotDisplayName(slot, engine), "big"));
    body.appendChild(label(slot.description, colors.muted, "small"));
    const [status, reason] = Compat.slotStatus(engine, projected, key);
    body.appendChild(
      card(
        { class: "flat" },
        stat("Status", status + (reason ? " — " + reason : ""), statusColor(status)),
        stat("Fitted", partName(projected[key])),
        stat("Install time", Fmt.duration(state.installTime(key))),
      ),
    );
    const options = Compat.optionsFor(engine, key);
    if (options.length === 0) body.appendChild(empty("No parts for this slot fit this engine."));
    for (const part of options) body.appendChild(partCard(engine, build, projected, key, part));
  };

  const refresh = (): void => {
    clear(body);
    const info = activeBuild(state);
    if (!info) {
      body.appendChild(empty("Select or create a build first.", "Builds", () => ctx.open("builds")));
      return;
    }
    const projected = projectedOf(info.build, state.jobs);
    if (state.visiting()) body.appendChild(muted("You are looking at a visitor's build: parts apply to your own active build."));
    if (slotKey && SLOT_BY_KEY[slotKey]) slotView(info.engine, info.build, projected, slotKey);
    else slotList(info.engine, info.build, projected);
  };

  const panel: Panel = {
    id: "parts",
    title: "Parts",
    el: root,
    refresh,
    watches: set("builds", "activeBuild", "money", "ownedParts", "jobs", "engine", "focus"),
    opened: (args) => {
      const slot = (args as { slot?: unknown } | undefined)?.slot;
      if (typeof slot === "string" && SLOT_BY_KEY[slot]) {
        if (slot !== slotKey) clearPreview();
        slotKey = slot;
        focusSlot(slot);
      }
    },
    closed: () => {
      clearPreview();
    },
  };
  return panel;
}
