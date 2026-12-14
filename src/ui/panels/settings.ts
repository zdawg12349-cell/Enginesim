// Settings: six volume sliders (applied while dragging), units, fast
// install, hints, reduced motion, graphics quality, the save file (export,
// import, start over), the controls and the audio status.

import { VOLUME_KEYS, type VolumeKey } from "../../game/profile";
import { button, buttonRow, caption, card, choice, clear, h, label, muted, setEnabled, slider, stat, toggle } from "../dom";
import * as Fmt from "../fmt";
import { type Ctx, type Panel, scrolling, set } from "../panel";
import { colors } from "../theme";

export const VOLUME_LABELS: Record<VolumeKey, string> = {
  master: "Master",
  engine: "Engine (all engine sound)",
  exhaust: "Exhaust",
  turbo: "Turbo & blow-off",
  mechanical: "Mechanical & tools",
  ui: "Interface",
};

export const CONTROLS: [string, string][] = [
  ["W", "Full throttle (hold Shift for half)"],
  ["1 – 9 / 0", "Hold 10–90 % throttle / let go"],
  ["Space", "Launch control (two-step), while held"],
  ["F", "Show / hide the on-screen pedal"],
  ["G", "Frame the whole engine"],
  ["X / C / Z", "Exploded, cutaway, slow motion"],
  ["Drag / wheel", "Orbit and zoom (arrow keys and + / − too)"],
  ["Click a part", "Open its slot in the Parts tab"],
  ["Esc", "Close the panel"],
  ["Gamepad", "Right trigger throttle, X launch"],
];

/** File name for an exported save. */
export function saveFileName(date: Date): string {
  const two = (n: number): string => String(n).padStart(2, "0");
  return `engine-workshop-save-${date.getFullYear()}-${two(date.getMonth() + 1)}-${two(date.getDate())}.json`;
}

export function create(ctx: Ctx): Panel {
  const { root, body } = scrolling("settings");
  const state = ctx.state;
  let confirmReset = 0;
  let audioLine: HTMLElement | undefined;

  const download = (): void => {
    const text = ctx.game.exportSave();
    const blob = new Blob([text], { type: "application/json" });
    const url = URL.createObjectURL(blob);
    const a = h("a", { attrs: { href: url, download: saveFileName(new Date()) } });
    document.body.appendChild(a);
    a.click();
    a.remove();
    setTimeout(() => URL.revokeObjectURL(url), 2000);
    ctx.game.notify("Info", "Save file exported.");
  };

  const importText = (text: string): void => {
    const [ok, reason] = ctx.game.importSave(text);
    if (ok) ctx.game.notify("Info", "Save imported. Your previous save is kept as the backup.");
    else ctx.game.notify("Error", reason ?? "Could not import that file.");
  };

  const refresh = (): void => {
    clear(body);
    const settings = state.settings();

    // Sound.
    const audio = card({ name: "Audio" }, caption("SOUND"));
    audioLine = muted(ctx.app.audioStatus(), "audio-status");
    audio.appendChild(audioLine);
    for (const key of VOLUME_KEYS) {
      const s = slider(VOLUME_LABELS[key], 0, 1, 0.05, settings.volumes[key], (v) => Fmt.percent(v), (v) => {
        ctx.request("SetSettings", { volumes: { [key]: v } });
      }, `Volume_${key}`);
      audio.appendChild(s.el);
    }
    audio.appendChild(muted("Every sound is synthesised in your browser from each engine's real layout, firing order and parts — nothing is downloaded."));
    body.appendChild(audio);

    // General.
    const general = card({ name: "General" }, caption("GENERAL"), label("Units", colors.muted, "small"));
    general.appendChild(
      choice(
        [
          { value: "Metric", text: "Metric (Nm, °C, bar)" },
          { value: "Imperial", text: "Imperial (lb-ft, °F, psi)" },
        ],
        settings.units,
        (v) => ctx.request("SetSettings", { units: v }),
        "Units",
      ).el,
    );
    general.appendChild(label("Graphics", colors.muted, "small"));
    general.appendChild(
      choice(
        [
          { value: "High", text: "High (shadows, sharp)" },
          { value: "Low", text: "Low (faster)" },
        ],
        settings.graphics,
        (v) => ctx.request("SetSettings", { graphics: v }),
        "Graphics",
      ).el,
    );
    const toggles: [keyof typeof settings & ("fastInstall" | "showHints" | "reducedMotion" | "sandbox"), string][] = [
      ["sandbox", "Unlimited money (sandbox): everything is free and every engine is unlocked"],
      ["fastInstall", "Fast install (shorter install animations)"],
      ["showHints", "Show hints"],
      ["reducedMotion", "Reduced motion (no camera shake, fewer sparks)"],
    ];
    for (const [key, text] of toggles) {
      general.appendChild(toggle(text, settings[key] === true, (on) => ctx.request("SetSettings", { [key]: on }), `Toggle_${key}`).el);
    }
    body.appendChild(general);

    // Save file.
    const save = card(
      { name: "Save" },
      caption("SAVE FILE"),
      muted(
        `Progress is saved in this browser automatically${ctx.game.namespace !== "main" ? ` (profile "${ctx.game.namespace}")` : ""}. Export a file to keep a backup or move to another computer or browser.`,
      ),
    );
    const fileInput = h("input", { class: "hidden-file", attrs: { type: "file", accept: ".json,application/json", "aria-label": "Save file to import" } });
    fileInput.addEventListener("change", () => {
      const file = fileInput.files?.[0];
      if (!file) return;
      if (file.size > 5_000_000) {
        ctx.game.notify("Error", "That file is too large to be a save.");
        return;
      }
      const reader = new FileReader();
      reader.onload = () => importText(String(reader.result ?? ""));
      reader.onerror = () => ctx.game.notify("Error", "Could not read that file.");
      reader.readAsText(file);
      fileInput.value = "";
    });
    const busy = ctx.game.isBusy();
    const importButton = button("Import save…", () => fileInput.click(), "secondary", { name: "Import" });
    const reset = button(
      confirmReset === 0 ? "Start over" : confirmReset === 1 ? "Really start over?" : "Yes, erase my progress",
      () => {
        if (confirmReset < 2) {
          confirmReset += 1;
          panel.refresh();
          return;
        }
        confirmReset = 0;
        const [ok, reason] = ctx.game.resetProgress();
        ctx.game.notify(ok ? "Info" : "Error", ok ? "Started over. The previous save is kept as the backup." : reason ?? "Could not reset.");
      },
      "danger",
      { name: "Reset" },
    );
    if (busy) {
      setEnabled(importButton, false, "Stop the engine and finish any work first.");
      setEnabled(reset, false, "Stop the engine and finish any work first.");
    }
    save.appendChild(buttonRow([button("Export save", download, "secondary", { name: "Export" }), importButton, reset]));
    save.appendChild(fileInput);
    if (confirmReset > 0) save.appendChild(label("Starting over erases your money, engines, parts and builds on this browser. Export a save first if you might want them back.", colors.warn, "small"));
    body.appendChild(save);

    // Controls.
    const help = card({ name: "Controls" }, caption("CONTROLS"));
    for (const [keys, text] of CONTROLS) help.appendChild(stat(keys, text));
    if (ctx.touch) help.appendChild(muted("Touch: drag to orbit, pinch to zoom, show the pedal to rev and hold LAUNCH for the two-step."));
    body.appendChild(help);

    body.appendChild(
      card(
        { name: "About" },
        caption("ABOUT"),
        muted("Engine Workshop: build, tune and run engines on a dyno. Everything runs in this one page, offline. 3D by three.js (MIT licence); all models, sounds and data are generated by the game itself."),
      ),
    );
  };

  const panel: Panel = {
    id: "settings",
    title: "Settings",
    el: root,
    refresh,
    step: () => {
      if (audioLine) {
        const text = ctx.app.audioStatus();
        if (audioLine.textContent !== text) audioLine.textContent = text;
      }
    },
    watches: set("settings", "all", "jobs", "engine"),
    closed: () => {
      confirmReset = 0;
    },
  };
  return panel;
}
