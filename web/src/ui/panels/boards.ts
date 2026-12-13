// Leaderboards (Overall, Naturally Aspirated, Stock Block, Diesel) of the
// builds on this computer, and visiting a build from a share code: its
// engine goes on a second stand where you can start it, hear it and run it
// on the dyno.

import { ENGINE_BY_ID } from "../../data/engines";
import { BOARDS, BOARD_NAMES, type Board } from "../../game/profile";
import { button, buttonRow, caption, card, choice, clear, h, label, muted, stat } from "../dom";
import * as Fmt from "../fmt";
import { type Ctx, type Panel, scrolling, set } from "../panel";
import { colors } from "../theme";

export function create(ctx: Ctx): Panel {
  const { root, body } = scrolling("boards");
  const state = ctx.state;
  let tab: Board = "Overall";
  let code = "";

  const visitCard = (): HTMLElement => {
    const el = card({ name: "Visit" }, caption("VISIT A BUILD"));
    const visitor = ctx.game.visitor;
    if (visitor) {
      const engine = ENGINE_BY_ID[visitor.build.engineId];
      el.appendChild(stat("Visiting", `${visitor.build.name} · ${engine?.name ?? "?"}`, colors.accent));
      if (visitor.build.bestResult) el.appendChild(stat("Their best", Fmt.power(visitor.build.bestResult.peakHp, ctx.units())));
      const looking = state.visiting();
      el.appendChild(
        buttonRow([
          button(looking ? "Back to my stand" : "Look at the visitor", () => ctx.request("Focus", { focus: looking ? "own" : "visitor" }), "primary", { name: "SwitchStand" }),
          button("Leave", () => ctx.request("LeaveVisitor"), "danger", { name: "Leave" }),
        ]),
      );
      el.appendChild(muted("You can start the visiting engine, rev it and run it on the dyno. Copy its tune to a build with the same engine from the Tune tab."));
    }
    const field = h("textarea", { class: "code-box", name: "CodeInput", attrs: { rows: "3", placeholder: "Paste a build code (EW1.…)", spellcheck: "false", "aria-label": "Build code" } });
    field.value = code;
    field.addEventListener("input", () => (code = field.value));
    field.addEventListener("keydown", (e) => e.stopPropagation());
    field.addEventListener("keyup", (e) => e.stopPropagation());
    el.appendChild(field);
    el.appendChild(
      buttonRow([
        button(
          "Load build",
          () => {
            const r = ctx.request("LoadShareCode", { code: code.trim() });
            if (r.ok) {
              code = "";
              ctx.game.notify("Info", `Loaded "${String(r.data)}" onto the visitor stand.`);
              panel.refresh();
            }
          },
          "secondary",
          { name: "LoadCode" },
        ),
      ]),
    );
    el.appendChild(muted("Share your own build from the Builds tab (Share code). Codes are checked before loading: only real parts and valid tunes get through."));
    return el;
  };

  const refresh = (): void => {
    clear(body);
    body.appendChild(choice(BOARDS.map((b) => ({ value: b, text: BOARD_NAMES[b] })), tab, (v) => {
      tab = v;
      panel.refresh();
    }, "Tabs").el);
    const board = card({ name: "Board" });
    const entries = state.profile.leaderboards[tab] ?? [];
    if (entries.length === 0) board.appendChild(muted("No results yet. Be the first: run the dyno!"));
    const units = ctx.units();
    const active = state.activeBuild();
    entries.forEach((entry, i) => {
      const engine = ENGINE_BY_ID[entry.engineId];
      const own = active !== undefined && active.name === entry.buildName && active.engineId === entry.engineId;
      board.appendChild(
        h(
          "div",
          { class: "board-row", name: `Entry${i + 1}` },
          stat(`#${i + 1}  ${entry.buildName}`, Fmt.power(entry.hp, units), own ? colors.accent : i < 3 ? colors.warn : undefined),
          muted(`${engine?.name ?? entry.engineId}  ·  ${Fmt.torque(entry.torque, units)}  ·  ${new Date(entry.time * 1000).toLocaleDateString()}`),
        ),
      );
    });
    body.appendChild(board);
    body.appendChild(
      label(
        tab === "NA"
          ? "Naturally aspirated builds only: no turbos."
          : tab === "StockBlock"
            ? "Builds on the factory engine block (every other part may change)."
            : tab === "Diesel"
              ? "Compression-ignition engines only."
              : "Every valid run.",
        colors.muted,
        "small",
      ),
    );
    body.appendChild(muted("Only valid dyno runs count: not aborted, covering at least 80% of the sweep on a complete engine. Each build keeps its best result; the boards are saved on this computer."));
    body.appendChild(visitCard());
  };

  const panel: Panel = {
    id: "boards",
    title: "Leaderboards",
    el: root,
    refresh,
    watches: set("leaderboards", "settings", "focus", "builds", "activeBuild"),
  };
  return panel;
}
