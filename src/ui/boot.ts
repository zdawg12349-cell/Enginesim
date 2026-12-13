// Starts the game in the page: the saved profile (localStorage), the 3D stage
// (when WebGL works), the synthesised audio, the input and the interface, and
// runs the frame loop.

import { AudioController, type AudioState } from "../audio/audioController";
import { Game, type KeyValueStore, MemoryStore, namespaceFrom } from "../game/game";
import { V3 } from "../view/math3d";
import { Stage } from "../view/stage";
import { h } from "./dom";
import { ThrottleInput } from "./input";
import { Interface, typing } from "./interface";
import { UiState } from "./state";

/** Longest frame the 3D view, audio and interface animate in one step (seconds). */
export const MAX_FRAME = 0.1;

/** The Settings line for the audio state. */
export function audioStatusText(status: { state: AudioState; loading: number; error?: string; worker: boolean }): string {
  switch (status.state) {
    case "locked":
      return "Sound starts on your first click, tap or key press.";
    case "loading":
      return `Sound is on. Building engine sounds… (${status.loading} group${status.loading === 1 ? "" : "s"} left)`;
    case "ready":
      return status.worker ? "Sound is on." : "Sound is on (built on the main thread: this browser has no worker support).";
    case "unsupported":
      return "This browser has no Web Audio: the game runs without sound.";
    case "error":
      return `Sound failed to start${status.error ? `: ${status.error}` : "."}`;
  }
}

/** localStorage when the browser allows it (file:// pages and private modes may not). */
export function pickStore(): { store: KeyValueStore; persistent: boolean } {
  try {
    const ls = window.localStorage;
    const probe = "__ew_probe__";
    ls.setItem(probe, "1");
    ls.removeItem(probe);
    return { store: ls, persistent: true };
  } catch {
    return { store: new MemoryStore(), persistent: false };
  }
}

/** The save slot named in the address (?profile=name), else "main". */
export function profileFrom(search: string): string {
  try {
    return namespaceFrom(new URLSearchParams(search).get("profile") ?? undefined);
  } catch {
    return "main";
  }
}

export function isTouch(): boolean {
  return typeof window !== "undefined" && (window.matchMedia?.("(pointer: coarse)").matches === true || navigator.maxTouchPoints > 0) && window.matchMedia?.("(hover: none)").matches === true;
}

export interface Running {
  game: Game;
  state: UiState;
  stage?: Stage;
  audio?: AudioController;
  ui: Interface;
  input: ThrottleInput;
  stop(): void;
}

function webglAvailable(): boolean {
  try {
    const canvas = document.createElement("canvas");
    return !!(canvas.getContext("webgl2") ?? canvas.getContext("webgl"));
  } catch {
    return false;
  }
}

export function start(root: HTMLElement): Running {
  const { store, persistent } = pickStore();
  const game = new Game({ store, namespace: profileFrom(location.search) });
  if (!persistent) game.loadNotes.push({ kind: "Warning", text: "This browser blocks local storage here: progress will not be kept after you close the page. Export a save from Settings to keep it." });
  const state = new UiState(game);

  // 3D stage.
  const stageHost = h("div", { class: "stage-host", name: "StageHost" });
  root.appendChild(stageHost);
  let stage: Stage | undefined;
  if (webglAvailable()) {
    try {
      stage = new Stage(stageHost, game);
    } catch (err) {
      console.error("[stage] could not start", err);
      stage = undefined;
      stageHost.textContent = "";
    }
  }
  if (!stage) {
    stageHost.appendChild(
      h(
        "div",
        { class: "stage-fallback", name: "NoWebGL" },
        h("p", { text: "This browser could not start the 3D view (WebGL is off or unsupported). Everything else works: build, tune, run and dyno engines from the menu." }),
      ),
    );
  }

  // Audio.
  let audio: AudioController | undefined;
  try {
    audio = new AudioController(game, {
      placement: {
        anchor: (name) => stage?.view.anchorWorld(name)?.p,
        origin: () => stage?.view.mount.p ?? V3.zero,
      },
      listener: () => {
        if (!stage) return undefined;
        const m = stage.camera.matrixWorld.elements;
        return {
          position: new V3(m[12], m[13], m[14]),
          forward: new V3(-m[8], -m[9], -m[10]),
          up: new V3(m[4], m[5], m[6]),
        };
      },
    });
  } catch (err) {
    console.error("[audio] could not start", err);
    audio = undefined;
  }
  const offAssembly = stage && audio ? stage.onAssembly((kind, world) => audio.onAssembly(kind, world)) : undefined;

  // Input and interface.
  const input = new ThrottleInput();
  input.bind();
  const ui = new Interface({
    game,
    state,
    input,
    stage,
    touch: isTouch(),
    audio: audio
      ? {
          playUi: (name, volume) => audio.playUi(name, volume),
          statusText: () => audioStatusText(audio.status()),
          unlock: () => audio.unlock(),
        }
      : undefined,
  });
  root.appendChild(ui.el);

  // Browsers only allow sound after a user gesture.
  const unlock = (e: Event): void => {
    if (!audio) return;
    if (e.type === "keydown" && typing(e.target)) return;
    const s = audio.status().state;
    if (s === "locked" || s === "ready" || s === "loading") audio.unlock();
  };
  window.addEventListener("pointerdown", unlock, true);
  window.addEventListener("keydown", unlock, true);

  // Save when the page is hidden or closed.
  const saveNow = (): void => {
    game.save();
  };
  const onVisibility = (): void => {
    if (document.hidden) saveNow();
  };
  document.addEventListener("visibilitychange", onVisibility);
  window.addEventListener("pagehide", saveNow);

  // Frame loop.
  let last = performance.now();
  let frame = 0;
  let stopped = false;
  const loop = (now: number): void => {
    if (stopped) return;
    frame = requestAnimationFrame(loop);
    // Game time follows the wall clock (install jobs finish while the tab is
    // in the background); everything that animates takes at most MAX_FRAME.
    const elapsed = Math.max(0, (now - last) / 1000);
    last = now;
    const dt = Math.min(elapsed, MAX_FRAME);
    try {
      const [throttle, launch] = input.step(dt);
      game.setInput(throttle, launch);
      game.tick(elapsed);
      state.step(dt);
      stage?.step(dt);
      audio?.step(dt);
      ui.step(dt);
    } catch (err) {
      // One bad frame must not stop the loop; report it once per second at most.
      reportFrameError(err);
    }
  };
  frame = requestAnimationFrame(loop);

  return {
    game,
    state,
    stage,
    audio,
    ui,
    input,
    stop: () => {
      stopped = true;
      cancelAnimationFrame(frame);
      game.save();
      offAssembly?.();
      window.removeEventListener("pointerdown", unlock, true);
      window.removeEventListener("keydown", unlock, true);
      document.removeEventListener("visibilitychange", onVisibility);
      window.removeEventListener("pagehide", saveNow);
      ui.dispose();
      input.dispose();
      audio?.dispose();
      stage?.dispose();
      state.dispose();
    },
  };
}

let lastFrameError = -Infinity;
function reportFrameError(err: unknown): void {
  const now = performance.now();
  if (now - lastFrameError < 1000) return;
  lastFrameError = now;
  console.error("[frame]", err);
}
