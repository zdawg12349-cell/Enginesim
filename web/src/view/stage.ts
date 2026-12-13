// The 3D stage: renderer, lights, the workshop bay, the engine on its stand,
// the install animation, effects and the orbit camera, kept in step with the
// game. One stand shows the focused build: the player's own active build, or
// a visiting build loaded from a share code.

import * as THREE from "three";
import { RoomEnvironment } from "three/examples/jsm/environments/RoomEnvironment.js";
import type { Game, Jobs } from "../game/game";
import type { Build } from "../game/profile";
import type { SimEvent } from "../sim/engineSimulation";
import { clamp } from "../util/math";
import { AssemblyAnimator, type AssemblyListener } from "./assemblyAnimator";
import { OrbitCamera, yawToward } from "./camera";
import { Effects } from "./effects";
import { EngineView, fromSnapshot } from "./engineView";
import { Garage, benchTop, standCFrame } from "./garage";
import { V3 } from "./math3d";
import { MOUNT_FACE_Z } from "./workshopLayout";

export type ViewMode = "exploded" | "cutaway" | "slowMotion";

export interface StageModes {
  focusSlot?: string;
  exploded: boolean;
  cutaway: boolean;
  slowMotion: boolean;
}

export type SimListener = (events: SimEvent[]) => void;

/** Camera distance that frames a radius. */
export function frameDistance(radius: number | undefined): number {
  return clamp((radius ?? 4) * 2.6, 5, 30);
}

/** The camera faces the engine from the aisle side, a little off its exhaust flank. */
export const DEFAULT_YAW = yawToward(new V3(-0.45, 0, -1));
export const DEFAULT_PITCH = (22 * Math.PI) / 180;
const FOCUS_REFRESH = 0.3;

/** Vertical field of view (degrees) for a view of this aspect: wider on tall, narrow views so the engine still fits. */
export function fovFor(aspect: number): number {
  return 50 + 12 * clamp((1 - aspect) / 0.45, 0, 1);
}

export interface Projection {
  /** Aspect of the whole (virtual) image the camera projects. */
  aspect: number;
  /** Vertical field of view of the whole image (degrees). */
  fov: number;
  /** undefined: no offset (the view is centred). */
  offset?: { fullWidth: number; fullHeight: number; x: number; y: number };
}

/**
 * Projection that centres the view in the part of a width x height canvas not
 * covered by the interface (left and bottom insets, CSS pixels), framed as if
 * that part were the whole window.
 */
export function projectionFor(width: number, height: number, left: number, bottom: number): Projection {
  const l = clamp(left, 0, width * 0.75);
  const b = clamp(bottom, 0, height * 0.8);
  const visibleW = width - l;
  const visibleH = height - b;
  const baseFov = fovFor(visibleW / visibleH);
  if (l < 0.5 && b < 0.5) return { aspect: width / height, fov: baseFov };
  const cx = l + visibleW / 2;
  const cy = visibleH / 2;
  const fullWidth = 2 * Math.max(cx, width - cx);
  const fullHeight = 2 * Math.max(cy, height - cy);
  // The visible part spans baseFov vertically: scale up for the larger virtual image.
  const tan = Math.tan(((baseFov / 2) * Math.PI) / 180) * (fullHeight / visibleH);
  const fov = (2 * Math.atan(tan) * 180) / Math.PI;
  return { aspect: fullWidth / fullHeight, fov, offset: { fullWidth, fullHeight, x: fullWidth / 2 - cx, y: fullHeight / 2 - cy } };
}

export class Stage {
  readonly renderer: THREE.WebGLRenderer;
  readonly scene = new THREE.Scene();
  readonly camera: THREE.PerspectiveCamera;
  readonly orbit: OrbitCamera;
  readonly garage: Garage;
  readonly view: EngineView;
  readonly animator: AssemblyAnimator;
  readonly effects: Effects;
  readonly modes: StageModes = { exploded: false, cutaway: false, slowMotion: false };
  private readonly game: Game;
  private readonly container: HTMLElement;
  private readonly raycaster = new THREE.Raycaster();
  private readonly unsubscribe: (() => void)[] = [];
  private readonly simListeners = new Set<SimListener>();
  private readonly pickListeners = new Set<(slot: string | undefined) => void>();
  private readonly modeListeners = new Set<(modes: StageModes) => void>();
  private resizeObserver?: ResizeObserver;
  private shownBuild?: string;
  /** Engine radius the camera distance was last chosen for. */
  private framedRadius = 0;
  private focusClock = 0;
  private graphics: "High" | "Low" = "High";
  private size = { width: 1, height: 1 };
  /** Screen area covered by the interface (CSS px), eased towards insetGoal. */
  private inset = { left: 0, bottom: 0 };
  private insetGoal = { left: 0, bottom: 0 };
  private environment?: THREE.Texture;
  private disposed = false;

  constructor(container: HTMLElement, game: Game) {
    this.container = container;
    this.game = game;
    const renderer = new THREE.WebGLRenderer({ antialias: true, powerPreference: "high-performance" });
    renderer.outputColorSpace = THREE.SRGBColorSpace;
    renderer.toneMapping = THREE.ACESFilmicToneMapping;
    renderer.toneMappingExposure = 1.05;
    renderer.shadowMap.enabled = true;
    renderer.shadowMap.type = THREE.PCFShadowMap;
    renderer.domElement.className = "stage-canvas";
    renderer.domElement.setAttribute("aria-label", "3D view of the engine on its stand");
    renderer.domElement.tabIndex = 0;
    container.appendChild(renderer.domElement);
    this.renderer = renderer;

    const scene = this.scene;
    scene.background = new THREE.Color(0x15171b);
    scene.fog = new THREE.Fog(0x15171b, 90, 200);
    // Soft image-based reflections for the metal; the bay light does the rest.
    const pmrem = new THREE.PMREMGenerator(renderer);
    const room = new RoomEnvironment();
    this.environment = pmrem.fromScene(room, 0.04).texture;
    room.traverse((o) => {
      const mesh = o as THREE.Mesh;
      if (mesh.isMesh) {
        mesh.geometry.dispose();
        const m = mesh.material;
        if (Array.isArray(m)) m.forEach((x) => x.dispose());
        else m.dispose();
      }
    });
    pmrem.dispose();
    scene.environment = this.environment;
    scene.environmentIntensity = 0.32;
    scene.add(new THREE.HemisphereLight(0xdfe6f0, 0x3a3631, 0.55));
    const fill = new THREE.DirectionalLight(0xfff4e6, 0.6);
    fill.position.set(-30, 40, -45);
    scene.add(fill);

    this.camera = new THREE.PerspectiveCamera(50, 1, 0.1, 400);
    this.camera.matrixAutoUpdate = false;
    this.orbit = new OrbitCamera(this.camera);
    this.orbit.bind(renderer.domElement);
    this.orbit.onClick = (x, y) => this.pickAt(x, y);

    this.garage = new Garage(scene);
    this.view = new EngineView(scene, { mount: standCFrame(), mountFaceZ: MOUNT_FACE_Z, bench: benchTop() });
    this.animator = new AssemblyAnimator(this.view);
    this.effects = new Effects(scene);

    this.unsubscribe.push(
      game.on("change", (dirty) => {
        if (dirty.all || dirty.activeBuild || dirty.builds || dirty.workshop) this.sync();
        if (dirty.all || dirty.settings) this.applySettings();
      }),
      game.on("focus", () => {
        this.sync();
        this.frame(false);
      }),
      game.on("jobs", (jobs) => this.applyJobs(jobs)),
      game.on("dyno", (message) => {
        if (message.visitor === (game.focus === "visitor")) this.view.setDyno(message.kind !== "result");
      }),
      game.on("sim", ({ visitor, events }) => {
        if (visitor !== (game.focus === "visitor")) return;
        for (const event of events) this.effects.onEvent(event, this.view);
        for (const fn of this.simListeners) fn(events);
      }),
    );

    this.applySettings();
    this.sync();
    this.applyJobs(game.jobs());
    this.resize();
    this.frame(false);
    this.orbit.snap();
    if (typeof ResizeObserver !== "undefined") {
      this.resizeObserver = new ResizeObserver(() => this.resize());
      this.resizeObserver.observe(container);
    } else {
      window.addEventListener("resize", this.onWindowResize);
    }
  }

  private onWindowResize = (): void => this.resize();

  // ----- listeners ----------------------------------------------------------------------

  /** Engine events of the engine on the stand (audio, interface). */
  onSim(fn: SimListener): () => void {
    this.simListeners.add(fn);
    return () => this.simListeners.delete(fn);
  }

  /** A part was clicked in the 3D view (undefined: empty space). */
  onPick(fn: (slot: string | undefined) => void): () => void {
    this.pickListeners.add(fn);
    return () => this.pickListeners.delete(fn);
  }

  onModes(fn: (modes: StageModes) => void): () => void {
    this.modeListeners.add(fn);
    return () => this.modeListeners.delete(fn);
  }

  /** Install animation beats (ratchet, torque, slide, ...). */
  onAssembly(fn: AssemblyListener): () => void {
    return this.animator.onEvent(fn);
  }

  // ----- game sync ------------------------------------------------------------------------

  private focusedBuild(): Build | undefined {
    return this.game.focusedBuild();
  }

  /** Shows the focused build and the bay look. */
  sync(): void {
    if (this.disposed) return;
    const build = this.focusedBuild();
    const previous = this.shownBuild;
    if (build) {
      this.view.setBuild(build.engineId, build.installed, build.paint);
      this.garage.setBoard(build.name);
    } else {
      this.view.setBuild(undefined);
      this.garage.setBoard("");
    }
    this.shownBuild = build ? build.id : undefined;
    if (previous !== this.shownBuild) {
      this.effects.reset();
      this.frame(false);
    } else if (!this.modes.focusSlot) {
      // The engine grew or shrank a lot (assembled, torn down): zoom to fit, keeping the angle.
      const radius = this.view.focusOf(undefined)?.radius ?? 4;
      if (Math.abs(radius - this.framedRadius) > 0.35 * Math.max(this.framedRadius, 1)) this.frame(true);
    }
    this.animator.buildChanged();
    this.garage.applyLook(this.game.profile.workshop);
  }

  private applyJobs(jobs: Jobs): void {
    // The install animation belongs to the own build on the stand.
    const job = this.game.focus === "own" ? jobs.current : undefined;
    this.animator.setJob(job && job.buildId === this.shownBuild ? job : undefined);
  }

  private applySettings(): void {
    const settings = this.game.profile.settings;
    this.setGraphics(settings.graphics);
    this.orbit.reducedMotion = settings.reducedMotion;
    this.effects.reducedMotion = settings.reducedMotion;
  }

  setGraphics(level: "High" | "Low"): void {
    this.graphics = level === "Low" ? "Low" : "High";
    const high = this.graphics === "High";
    const ratio = typeof window !== "undefined" ? window.devicePixelRatio || 1 : 1;
    this.renderer.setPixelRatio(high ? Math.min(ratio, 2) : Math.min(ratio, 1));
    if (this.renderer.shadowMap.enabled !== high) {
      this.renderer.shadowMap.enabled = high;
      this.garage.setShadows(high);
      // Materials compiled with or without shadow maps need a recompile.
      this.scene.traverse((o) => {
        const mesh = o as THREE.Mesh;
        if (!mesh.isMesh) return;
        const m = mesh.material;
        if (Array.isArray(m)) m.forEach((x) => (x.needsUpdate = true));
        else m.needsUpdate = true;
      });
    }
    this.resize();
  }

  // ----- view modes --------------------------------------------------------------------------

  setViewMode(key: ViewMode, on: boolean): void {
    this.modes[key] = on;
    this.view.setExploded(this.modes.exploded);
    this.view.setCutaway(this.modes.cutaway);
    this.view.setSlowMotion(this.modes.slowMotion);
    for (const fn of this.modeListeners) fn(this.modes);
  }

  toggleViewMode(key: ViewMode): void {
    this.setViewMode(key, !this.modes[key]);
  }

  /** Points the camera at a slot's part (undefined: the whole engine). */
  focusSlot(slot: string | undefined, keepAngles = true): void {
    this.modes.focusSlot = slot;
    this.frame(keepAngles);
    for (const fn of this.modeListeners) fn(this.modes);
  }

  /** Frames the engine (or the focused part); keepAngles keeps the player's angle. */
  frame(keepAngles: boolean): void {
    let focus = this.view.focusOf(this.modes.focusSlot) ?? this.view.focusOf(undefined);
    if (!focus) focus = { center: standCFrame().position, radius: 4 };
    if (!this.modes.focusSlot) this.framedRadius = focus.radius;
    this.orbit.orbit(
      focus.center,
      frameDistance(focus.radius),
      keepAngles ? undefined : DEFAULT_YAW,
      keepAngles ? undefined : DEFAULT_PITCH,
      0,
    );
  }

  /** Resets the camera to the default view of the whole engine. */
  resetCamera(): void {
    this.modes.focusSlot = undefined;
    this.frame(false);
    for (const fn of this.modeListeners) fn(this.modes);
  }

  // ----- picking ------------------------------------------------------------------------------

  private pickAt(clientX: number, clientY: number): void {
    const rect = this.renderer.domElement.getBoundingClientRect();
    if (rect.width <= 0 || rect.height <= 0) return;
    const ndc = new THREE.Vector2(((clientX - rect.left) / rect.width) * 2 - 1, -((clientY - rect.top) / rect.height) * 2 + 1);
    this.raycaster.setFromCamera(ndc, this.camera);
    const slot = this.view.pick(this.raycaster);
    for (const fn of this.pickListeners) fn(slot);
  }

  // ----- frame ------------------------------------------------------------------------------------

  resize(): void {
    const width = Math.max(1, this.container.clientWidth);
    const height = Math.max(1, this.container.clientHeight);
    this.renderer.setSize(width, height, false);
    this.size = { width, height };
    this.applyProjection();
  }

  /**
   * Tells the stage how much of it the interface covers (CSS pixels from the
   * left and bottom edges): the engine is kept centred in the rest.
   */
  setInsets(left: number, bottom: number, instant = false): void {
    this.insetGoal = { left: Math.max(0, left || 0), bottom: Math.max(0, bottom || 0) };
    if (instant) {
      this.inset = { ...this.insetGoal };
      this.applyProjection();
    }
  }

  private applyProjection(): void {
    const { width, height } = this.size;
    const p = projectionFor(width, height, this.inset.left, this.inset.bottom);
    const camera = this.camera;
    camera.aspect = p.aspect;
    camera.fov = p.fov;
    if (p.offset) camera.setViewOffset(p.offset.fullWidth, p.offset.fullHeight, p.offset.x, p.offset.y, width, height);
    else camera.clearViewOffset();
    camera.updateProjectionMatrix();
  }

  private easeInsets(dt: number): void {
    const goal = this.insetGoal;
    const cur = this.inset;
    if (Math.abs(goal.left - cur.left) < 0.5 && Math.abs(goal.bottom - cur.bottom) < 0.5) {
      if (goal.left !== cur.left || goal.bottom !== cur.bottom) {
        this.inset = { ...goal };
        this.applyProjection();
      }
      return;
    }
    const k = 1 - Math.exp(-dt * 9);
    this.inset = { left: cur.left + (goal.left - cur.left) * k, bottom: cur.bottom + (goal.bottom - cur.bottom) * k };
    this.applyProjection();
  }

  /** Advances the animation and renders one frame (dt in seconds). */
  step(dt: number): void {
    if (this.disposed) return;
    const session = this.game.focused();
    const snap = session?.sim.snapshot();
    this.view.setTelemetry(fromSnapshot(snap));
    this.animator.step(this.game.time);
    this.view.step(dt);
    this.effects.step(dt, this.view, snap);
    // Keep following the focused part as the engine changes (rebuilt,
    // exploded) without overriding the player's zoom and angle.
    this.focusClock += dt;
    if (this.focusClock > FOCUS_REFRESH) {
      this.focusClock = 0;
      const focus = this.view.focusOf(this.modes.focusSlot) ?? this.view.focusOf(undefined);
      if (focus) this.orbit.focusGoal = focus.center;
    }
    let shake = 0;
    if (snap && snap.running) shake = clamp(snap.rpm / 9000, 0, 1) * 0.5 + (snap.limiter ? 0.4 : 0);
    this.orbit.setShake(shake);
    this.easeInsets(dt);
    this.orbit.step(dt);
    this.renderer.render(this.scene, this.camera);
  }

  /** World position of the camera (audio listener). */
  listenerPosition(): V3 {
    const p = this.camera.position;
    return new V3(p.x, p.y, p.z);
  }

  dispose(): void {
    if (this.disposed) return;
    this.disposed = true;
    for (const off of this.unsubscribe) off();
    this.resizeObserver?.disconnect();
    window.removeEventListener("resize", this.onWindowResize);
    this.orbit.dispose();
    this.animator.dispose();
    this.effects.dispose();
    this.view.dispose();
    this.garage.dispose();
    this.environment?.dispose();
    this.renderer.dispose();
    this.renderer.domElement.remove();
  }
}
