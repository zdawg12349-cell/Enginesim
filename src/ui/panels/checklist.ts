// Checklist: the 24 installation steps of the active build with their
// status and the reason for anything blocked, what still stops the engine
// from starting, soft warnings, and one-click stock assembly / teardown.

import type { EngineDef } from "../../data/engines";
import { SLOTS, slotDisplayName } from "../../data/slots";
import * as Compat from "../../sim/compatibility";
import { bar, button, buttonRow, caption, card, clear, empty, h, heading, label, muted, pill, setEnabled } from "../dom";
import { type Ctx, type Panel, activeBuild, partName, projected, scrolling, set } from "../panel";
import { colors, statusColor } from "../theme";

export interface Row {
  index: number;
  key: string;
  name: string;
  group: string;
  status: Compat.SlotStatus;
  reason?: string;
  part?: string;
}

/** Rows of the checklist. */
export function rows(engine: EngineDef, installed: Record<string, string>): Row[] {
  return SLOTS.map((slot) => {
    const [status, reason] = Compat.slotStatus(engine, installed, slot.key);
    return {
      index: slot.index,
      key: slot.key,
      name: slotDisplayName(slot, engine),
      group: slot.group,
      status,
      reason,
      part: Object.prototype.hasOwnProperty.call(installed, slot.key) ? installed[slot.key] : undefined,
    };
  });
}

export function statusText(status: Compat.SlotStatus): string {
  return status === "NotRequired" ? "Not needed" : status;
}

export function create(ctx: Ctx): Panel {
  const { root, body } = scrolling("checklist");
  const state = ctx.state;
  let confirmTeardown = false;

  const refresh = (): void => {
    clear(body);
    const info = activeBuild(state);
    if (!info) {
      body.appendChild(empty("Select or create a build first.", "Builds", () => ctx.open("builds")));
      return;
    }
    const { build, engine } = info;
    const installed = build.installed;
    const [done, total] = Compat.progress(engine, installed);
    const summary = card({ name: "Summary" }, heading(build.name), muted(`${engine.name}  ·  ${done} of ${total} steps complete`), bar(done / Math.max(total, 1), colors.good, 8, "Progress").el);
    const [canStart, missing] = Compat.canStart(engine, installed);
    if (canStart) summary.appendChild(label("✓ Ready to start", colors.good));
    else {
      summary.appendChild(label("Cannot start yet:", colors.warn));
      missing.slice(0, 4).forEach((why) => summary.appendChild(muted("• " + why)));
      if (missing.length > 4) summary.appendChild(muted(`…and ${missing.length - 4} more`));
    }
    const allowed = ctx.game.workAllowed();
    const assemble = button("Assemble factory parts", () => ctx.request("AssembleStock"), "primary", { name: "Assemble" });
    const teardown = button(
      confirmTeardown ? "Confirm teardown" : "Tear down",
      () => {
        if (confirmTeardown) {
          confirmTeardown = false;
          ctx.request("Teardown");
        } else {
          confirmTeardown = true;
          panel.refresh();
        }
      },
      "danger",
      { name: "Teardown" },
    );
    if (!allowed[0]) {
      setEnabled(assemble, false, allowed[1]);
      setEnabled(teardown, false, allowed[1]);
    }
    if (state.visiting()) {
      const why = "You are looking at a visitor's build. Go back to your own stand first.";
      setEnabled(assemble, false, why);
      setEnabled(teardown, false, why);
    }
    summary.appendChild(buttonRow([assemble, teardown, button("Job queue", () => ctx.open("jobs"), "ghost", { name: "Jobs" })]));
    if (confirmTeardown) summary.appendChild(muted("Tear down removes every part except the block, one job at a time, in reverse assembly order."));
    if (state.busy()) summary.appendChild(muted("Work in progress: new jobs join the queue. The rows below show the parts fitted right now."));
    body.appendChild(summary);

    const warnings = Compat.warnings(engine, installed);
    if (warnings.length > 0) {
      body.appendChild(card({ name: "Warnings" }, caption("BUILD WARNINGS", colors.warn), warnings.map((w) => muted("• " + w))));
    }

    const queued = projected(build, state.jobs);
    let group = "";
    for (const row of rows(engine, installed)) {
      if (row.group !== group) {
        group = row.group;
        body.appendChild(h("div", { class: "group-title", text: group.toUpperCase() }));
      }
      const color = statusColor(row.status);
      const pending = queued[row.key] !== installed[row.key];
      const item = h(
        "button",
        {
          class: "slot-row",
          name: `Row_${row.key}`,
          style: { "--status": color },
          attrs: { type: "button", "aria-label": `${row.index}. ${row.name}: ${statusText(row.status)}` },
          on: {
            click: () => {
              ctx.sound("click");
              ctx.open("parts", { slot: row.key });
            },
          },
        },
        h("span", { class: "slot-text" }, h("span", { class: "slot-name", text: `${row.index}. ${row.name}` }), h("span", { class: "slot-detail" + (row.status === "Incompatible" ? " danger" : ""), text: row.part ? partName(row.part) : row.reason ?? "Empty" })),
        pending ? pill("Queued", colors.warn) : null,
        pill(statusText(row.status), color),
      );
      body.appendChild(item);
    }
  };

  const panel: Panel = {
    id: "checklist",
    title: "Checklist",
    el: root,
    refresh,
    watches: set("builds", "activeBuild", "jobs", "engine", "focus"),
    closed: () => {
      confirmTeardown = false;
    },
  };
  return panel;
}
