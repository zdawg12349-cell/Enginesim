// Builds: every saved build (select, rename, duplicate, share, delete) and
// starting a new build on an owned engine.

import { ENGINES, ENGINE_BY_ID } from "../../data/engines";
import * as Progression from "../../data/progression";
import type { Build } from "../../game/profile";
import * as Compat from "../../sim/compatibility";
import { button, buttonRow, card, clear, empty, h, heading, muted, pill, pills, setEnabled, textbox } from "../dom";
import * as Fmt from "../fmt";
import { type Ctx, type Panel, scrolling, set } from "../panel";
import { colors } from "../theme";

/** Copies text to the clipboard (falls back to selecting it in a field). */
export function copyText(text: string, field?: HTMLTextAreaElement | HTMLInputElement): Promise<boolean> {
  const fallback = (): boolean => {
    if (!field) return false;
    field.focus();
    field.select();
    try {
      return document.execCommand("copy");
    } catch {
      return false;
    }
  };
  if (typeof navigator !== "undefined" && navigator.clipboard && window.isSecureContext) {
    return navigator.clipboard.writeText(text).then(
      () => true,
      () => fallback(),
    );
  }
  return Promise.resolve(fallback());
}

/** A read-only code box with a Copy button. */
export function codeBox(ctx: Ctx, code: string, name: string): HTMLDivElement {
  const field = h("textarea", { class: "code-box", name, attrs: { readonly: "", rows: "3", spellcheck: "false", "aria-label": "Build code" } });
  field.value = code;
  field.addEventListener("focus", () => field.select());
  const copy = button(
    "Copy code",
    () => {
      void copyText(code, field).then((ok) => {
        ctx.game.notify(ok ? "Info" : "Warning", ok ? "Build code copied." : "Select the code and copy it with Ctrl+C / ⌘C.");
      });
    },
    "secondary",
    { name: "CopyCode" },
  );
  return h("div", { class: "code" }, field, buttonRow([copy]));
}

export function create(ctx: Ctx): Panel {
  const { root, body } = scrolling("builds");
  const state = ctx.state;
  let renaming: string | undefined;
  let confirmDelete: string | undefined;
  let confirmSwitch: string | undefined;
  let newEngine: string | undefined;
  let newName = "";
  let shareCode: { buildId: string; code: string } | undefined;

  const buildCard = (build: Build, active: boolean): HTMLElement => {
    const engine = ENGINE_BY_ID[build.engineId];
    const el = card({ name: `Build_${build.id}`, class: active ? "card-active" : "" });
    if (renaming === build.id) {
      const box = textbox(
        build.name,
        "Build name",
        (text) => {
          renaming = undefined;
          const name = text.trim();
          if (name.length > 0 && name !== build.name) ctx.request("RenameBuild", { buildId: build.id, name });
          panel.refresh();
        },
        "NameBox",
      );
      el.appendChild(box);
      queueMicrotask(() => {
        box.focus();
        box.select();
      });
    } else {
      el.appendChild(heading(build.name));
    }
    const [done, total] = engine ? Compat.progress(engine, build.installed) : [0, 0];
    el.appendChild(
      muted(
        `${engine ? engine.name : "Unknown engine"}  ·  ${done} / ${total} parts  ·  ${
          build.bestResult ? "best " + Fmt.power(build.bestResult.peakHp, ctx.units()) : "no dyno run yet"
        }`,
      ),
    );
    el.appendChild(
      pills(active && pill("Active", colors.accent), build.completedOnce && pill("Completed", colors.good), build.results.length > 0 && pill(`${build.results.length} dyno run${build.results.length === 1 ? "" : "s"}`, colors.info)),
    );
    const buttons: HTMLElement[] = [];
    if (!active) {
      // Switching builds cancels queued install work, so that needs a second press.
      const confirming = confirmSwitch === build.id;
      const select = button(
        confirming ? "Confirm switch" : "Select",
        () => {
          if (state.busy() && !confirming) {
            confirmSwitch = build.id;
            panel.refresh();
            return;
          }
          confirmSwitch = undefined;
          ctx.request("SelectBuild", { buildId: build.id });
        },
        "primary",
        { name: "Select" },
      );
      const allowed = ctx.game.workAllowed();
      if (!allowed[0]) setEnabled(select, false, allowed[1]);
      buttons.push(select);
    }
    buttons.push(
      button(
        "Rename",
        () => {
          renaming = build.id;
          panel.refresh();
        },
        "secondary",
        { name: "Rename" },
      ),
    );
    const duplicate = button("Duplicate", () => ctx.request("DuplicateBuild", { buildId: build.id }), "secondary", { name: "Duplicate" });
    if (state.buildList().length >= Progression.MAX_BUILDS) setEnabled(duplicate, false, "Build limit reached.");
    buttons.push(duplicate);
    if (active) {
      buttons.push(
        button(
          shareCode?.buildId === build.id ? "Hide code" : "Share code",
          () => {
            if (shareCode?.buildId === build.id) shareCode = undefined;
            else {
              const r = ctx.request("ShareCode");
              if (r.ok && typeof r.data === "string") shareCode = { buildId: build.id, code: r.data };
            }
            panel.refresh();
          },
          "secondary",
          { name: "Share" },
        ),
      );
    }
    const del = button(
      confirmDelete === build.id ? "Confirm delete" : "Delete",
      () => {
        if (confirmDelete === build.id) {
          confirmDelete = undefined;
          ctx.request("DeleteBuild", { buildId: build.id });
        } else {
          confirmDelete = build.id;
          panel.refresh();
        }
      },
      "danger",
      { name: "Delete" },
    );
    if (state.buildList().length <= 1) setEnabled(del, false, "Keep at least one build. Create another one first.");
    buttons.push(del);
    el.appendChild(buttonRow(buttons));
    if (confirmSwitch === build.id) el.appendChild(muted("Switching builds cancels the install work still queued on the stand."));
    if (confirmDelete === build.id) el.appendChild(muted("Deleting removes the build, its tunes and dyno history. Bought parts stay in your inventory."));
    if (shareCode && shareCode.buildId === build.id) {
      el.appendChild(
        muted("Anyone can paste this code into Boards → Visit a build to see your engine, its parts, paint and tune and run it on their dyno. It does not include your money or other builds."),
      );
      el.appendChild(codeBox(ctx, shareCode.code, "ShareCode"));
    }
    return el;
  };

  const newBuildCard = (): HTMLElement => {
    const el = card({ name: "NewBuild" }, heading("New build"));
    const owned = ENGINES.filter((e) => state.ownsEngine(e.id));
    if (owned.length === 0) {
      el.appendChild(muted("Buy an engine in the Engines tab to start a build."));
      return el;
    }
    if (!newEngine || !state.ownsEngine(newEngine)) newEngine = owned[0].id;
    const list = h("div", { class: "radio-list", attrs: { role: "radiogroup", "aria-label": "Engine" } });
    for (const engine of owned) {
      const selected = engine.id === newEngine;
      const b = button(
        (selected ? "● " : "○ ") + engine.name,
        () => {
          newEngine = engine.id;
          panel.refresh();
        },
        selected ? "primary" : "ghost",
        { name: `Engine_${engine.id}`, class: "wide left" },
      );
      b.setAttribute("role", "radio");
      b.setAttribute("aria-checked", selected ? "true" : "false");
      list.appendChild(b);
    }
    el.appendChild(list);
    const name = textbox(newName, "Name (optional)", (text) => (newName = text), "NewName");
    name.addEventListener("input", () => (newName = name.value));
    el.appendChild(name);
    const createButton = button(
      "Create build",
      () => {
        const payload: Record<string, unknown> = { engineId: newEngine };
        if (newName.trim().length > 0) payload.name = newName.trim();
        const r = ctx.request("NewBuild", payload);
        if (r.ok) {
          newName = "";
          ctx.open("checklist");
        }
      },
      "primary",
      { name: "Create" },
    );
    const allowed = ctx.game.workAllowed();
    if (state.buildList().length >= Progression.MAX_BUILDS) {
      setEnabled(createButton, false, "Build limit reached.");
      el.appendChild(muted(`You can keep up to ${Progression.MAX_BUILDS} builds. Delete one to start another.`));
    } else if (!allowed[0]) setEnabled(createButton, false, allowed[1]);
    else if (state.busy()) setEnabled(createButton, false, "Wait for the installation work to finish.");
    el.appendChild(buttonRow([createButton]));
    return el;
  };

  const refresh = (): void => {
    clear(body);
    const list = state.buildList();
    if (list.length === 0) body.appendChild(empty("No builds yet. Start one below."));
    const active = state.activeBuild();
    body.appendChild(muted(`${list.length} / ${Progression.MAX_BUILDS} builds saved on this computer`));
    if (state.visiting()) body.appendChild(muted("You are looking at a visiting build. Selecting one of yours takes you back to your own stand."));
    for (const build of list) body.appendChild(buildCard(build, active !== undefined && active.id === build.id));
    body.appendChild(newBuildCard());
  };

  const panel: Panel = {
    id: "builds",
    title: "Builds",
    el: root,
    refresh,
    watches: set("builds", "buildOrder", "activeBuild", "ownedEngines", "jobs", "engine", "focus", "settings"),
    closed: () => {
      renaming = undefined;
      confirmDelete = undefined;
      confirmSwitch = undefined;
      shareCode = undefined;
    },
  };
  return panel;
}
