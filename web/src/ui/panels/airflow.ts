// Turbo / airflow diagram of the build on the stand: where the air goes
// from the filter to the cylinders and out through the exhaust, with the
// real layout (naturally aspirated, single, twin or compound turbos), the
// intercooler, wastegate bypass and blow-off valve, and live values from
// the simulation on each component. Flow dots move with the mass flow.

import type { EngineDef } from "../../data/engines";
import type { Spec } from "../../sim/buildModel";
import * as Units from "../../util/units";
import { card, clear, empty, h, label, muted, stat } from "../dom";
import * as Fmt from "../fmt";
import { type Ctx, type Panel, focusedBuild, scrolling, set } from "../panel";
import { colors } from "../theme";

export interface Node {
  id: string;
  label: string;
  x: number;
  y: number;
  kind: string;
  unit?: number;
}

export type EdgeKind = "air" | "charge" | "exhaust" | "bypass" | "vent" | "shaft";

export interface Edge {
  from: string;
  to: string;
  kind: EdgeKind;
}

/**
 * Diagram of a build. Coordinates are fractions of the canvas; intake runs
 * left to right along the top, exhaust right to left along the bottom.
 */
export function diagram(engine: EngineDef, spec: Spec): [Node[], Edge[]] {
  const nodes: Node[] = [];
  const edges: Edge[] = [];
  const node = (id: string, text: string, x: number, y: number, kind: string, unit?: number): void => {
    nodes.push({ id, label: text, x, y, kind, unit });
  };
  const edge = (from: string, to: string, kind: EdgeKind): void => {
    edges.push({ from, to, kind });
  };
  const config = spec.turboConfig || "NA";
  const diesel = engine.fuel === "Diesel";
  const intakeEnd = spec.itb ? "Individual throttles" : diesel ? "Intake manifold" : "Throttle body";

  node("filter", "Air filter", 0.08, 0.16, "intake");
  node("engine", engine.name, 0.86, 0.5, "engine");
  node("throttle", intakeEnd, 0.7, 0.16, "throttle");
  edge("throttle", "engine", "charge");
  node("tail", spec.sound.hasMuffler ? "Muffler" : "Open exhaust", 0.08, 0.84, "tail");

  if (config === "NA") {
    edge("filter", "throttle", "air");
    node("headers", spec.equalLength ? "Equal-length headers" : "Exhaust manifold", 0.62, 0.84, "exhaust");
    edge("engine", "headers", "exhaust");
    node("pipe", "Down-pipe & cat", 0.35, 0.84, "exhaust");
    edge("headers", "pipe", "exhaust");
    edge("pipe", "tail", "exhaust");
    return [nodes, edges];
  }

  const hasIc = (spec.intercooler?.effectiveness ?? 0) > 0;
  if (hasIc) {
    node("ic", spec.intercooler.airToWater ? "Water intercooler" : "Intercooler", 0.52, 0.16, "intercooler");
    edge("ic", "throttle", "charge");
  }
  const chargeTarget = hasIc ? "ic" : "throttle";
  node("manifold", "Exhaust manifold", 0.66, 0.84, "exhaust");
  edge("engine", "manifold", "exhaust");
  node("pipe", "Down-pipe", 0.24, 0.84, "exhaust");
  edge("pipe", "tail", "exhaust");

  if (config === "Compound") {
    // Series: the LP compressor feeds the HP compressor; exhaust drives HP then LP.
    node("comp2", "LP compressor", 0.22, 0.16, "compressor", 2);
    node("comp1", "HP compressor", 0.37, 0.16, "compressor", 1);
    edge("filter", "comp2", "air");
    edge("comp2", "comp1", "charge");
    edge("comp1", chargeTarget, "charge");
    node("turb1", "HP turbine", 0.5, 0.84, "turbine", 1);
    node("turb2", "LP turbine", 0.37, 0.84, "turbine", 2);
    edge("manifold", "turb1", "exhaust");
    edge("turb1", "turb2", "exhaust");
    edge("turb2", "pipe", "exhaust");
    node("wastegate", "Wastegate", 0.44, 0.66, "wastegate");
    edge("manifold", "wastegate", "bypass");
    edge("wastegate", "pipe", "bypass");
  } else if (config === "Twin") {
    node("comp1", "Compressor A", 0.3, 0.08, "compressor", 1);
    node("comp2", "Compressor B", 0.3, 0.26, "compressor", 2);
    edge("filter", "comp1", "air");
    edge("filter", "comp2", "air");
    edge("comp1", chargeTarget, "charge");
    edge("comp2", chargeTarget, "charge");
    node("turb1", "Turbine A", 0.45, 0.76, "turbine", 1);
    node("turb2", "Turbine B", 0.45, 0.92, "turbine", 2);
    edge("manifold", "turb1", "exhaust");
    edge("manifold", "turb2", "exhaust");
    edge("turb1", "pipe", "exhaust");
    edge("turb2", "pipe", "exhaust");
    node("wastegate", "Wastegates", 0.58, 0.64, "wastegate");
    edge("manifold", "wastegate", "bypass");
    edge("wastegate", "pipe", "bypass");
  } else {
    node("comp1", "Compressor", 0.3, 0.16, "compressor", 1);
    edge("filter", "comp1", "air");
    edge("comp1", chargeTarget, "charge");
    node("turb1", "Turbine", 0.45, 0.84, "turbine", 1);
    edge("manifold", "turb1", "exhaust");
    edge("turb1", "pipe", "exhaust");
    node("wastegate", spec.wastegate?.external ? "External wastegate" : "Wastegate", 0.55, 0.64, "wastegate");
    edge("manifold", "wastegate", "bypass");
    edge("wastegate", "pipe", "bypass");
  }
  // The turbine shaft drives the compressor of the same unit.
  for (const n of [...nodes]) if (n.kind === "turbine") edge(n.id, `comp${n.unit}`, "shaft");
  const bov = spec.bov?.kind ?? "None";
  if (bov !== "None") {
    node("bov", `Blow-off valve (${bov})`, 0.52, 0.38, "bov");
    edge(chargeTarget, "bov", "vent");
  }
  if (spec.wastegate?.vented) {
    node("screamer", "Screamer pipe", 0.6, 0.5, "vent");
    edge("wastegate", "screamer", "vent");
  }
  return [nodes, edges];
}

export const EDGE_COLORS: Record<EdgeKind, string> = {
  air: "#78b4ff",
  charge: "#5096ff",
  exhaust: "#ff783c",
  bypass: "#ffb450",
  vent: "#c8c8d2",
  shaft: "#8c8c96",
};

const SVG = "http://www.w3.org/2000/svg";
const W = 440;
const HGT = 340;

function svg<K extends keyof SVGElementTagNameMap>(tag: K, attrs: Record<string, string | number>): SVGElementTagNameMap[K] {
  const el = document.createElementNS(SVG, tag);
  for (const [k, v] of Object.entries(attrs)) el.setAttribute(k, String(v));
  return el;
}

/** Splits a label into lines of at most `width` characters. */
export function wrap(text: string, width: number): string[] {
  const lines: string[] = [];
  let line = "";
  for (const word of text.split(" ")) {
    if (line && (line + " " + word).length > width) {
      lines.push(line);
      line = word;
    } else line = line ? line + " " + word : word;
  }
  if (line) lines.push(line);
  return lines.slice(0, 2);
}

const EXPLAIN: Record<string, string> = {
  NA: "Naturally aspirated: the pistons draw air in at atmospheric pressure. Power depends on how well the intake, cams and exhaust let the engine breathe.",
  Single: "One turbocharger: exhaust spins the turbine, which drives the compressor on the same shaft. The wastegate bypasses exhaust around the turbine to hold the boost target.",
  Twin: "Parallel twin turbos: each bank drives its own smaller turbo. Smaller wheels spin up faster than one big unit of the same total flow.",
  Compound: "Compound (series) turbos: the large low-pressure stage feeds the small high-pressure stage, so pressure ratios multiply. Instant response from the small stage, high-RPM airflow from the large one.",
};

interface Dot {
  el: SVGCircleElement;
  edge: Edge;
  a: [number, number];
  b: [number, number];
  phase: number;
}

export function create(ctx: Ctx): Panel {
  const { root, body } = scrolling("turbo");
  const state = ctx.state;
  const values = new Map<string, SVGTextElement>();
  const dots: Dot[] = [];
  let currentKey = "";

  const draw = (engine: EngineDef, spec: Spec): void => {
    clear(body);
    values.clear();
    dots.length = 0;
    const [nodes, edges] = diagram(engine, spec);
    const byId = new Map(nodes.map((n) => [n.id, n]));
    const canvas = svg("svg", { viewBox: `0 0 ${W} ${HGT}`, class: "airflow", role: "img", "aria-label": `Airflow diagram: ${spec.turboConfig}` });
    const pos = (n: Node): [number, number] => [n.x * W, n.y * HGT];
    for (const e of edges) {
      const a = byId.get(e.from);
      const b = byId.get(e.to);
      if (!a || !b) continue;
      const [x1, y1] = pos(a);
      const [x2, y2] = pos(b);
      canvas.appendChild(
        svg("line", {
          x1,
          y1,
          x2,
          y2,
          stroke: EDGE_COLORS[e.kind],
          "stroke-width": e.kind === "shaft" ? 2 : 4,
          "stroke-opacity": e.kind === "shaft" ? 0.5 : 0.75,
          "stroke-dasharray": e.kind === "shaft" ? "4 4" : "none",
          "stroke-linecap": "round",
        }),
      );
      if (e.kind !== "shaft") {
        for (let k = 0; k < 2; k++) {
          const dot = svg("circle", { r: 3.2, fill: EDGE_COLORS[e.kind], cx: x1, cy: y1 });
          canvas.appendChild(dot);
          dots.push({ el: dot, edge: e, a: [x1, y1], b: [x2, y2], phase: k / 2 });
        }
      }
    }
    for (const n of nodes) {
      const [x, y] = pos(n);
      const w = n.kind === "engine" ? 100 : 94;
      const g = svg("g", { "data-node": n.id });
      g.appendChild(
        svg("rect", {
          x: x - w / 2,
          y: y - 21,
          width: w,
          height: 42,
          rx: 6,
          fill: n.kind === "engine" ? colors.accentDark : colors.raised,
          stroke: colors.stroke,
        }),
      );
      const lines = wrap(n.label, 17);
      lines.forEach((line, i) => {
        const t = svg("text", { x, y: y - 9 + i * 10 - (lines.length - 1) * 3, "text-anchor": "middle", class: "airflow-label" });
        t.textContent = line;
        g.appendChild(t);
      });
      const v = svg("text", { x, y: y + 15, "text-anchor": "middle", class: "airflow-value" });
      g.appendChild(v);
      values.set(n.id, v);
      canvas.appendChild(g);
    }
    body.appendChild(h("div", { class: "airflow-wrap" }, canvas));
    // The tail box names the silencer fitted (a fixed property of the build).
    const tail = values.get("tail");
    if (tail && spec.sound.hasMuffler) tail.textContent = spec.sound.mufflerKind;

    const config = spec.turboConfig || "NA";
    const explain = card({ name: "Explain" }, label(EXPLAIN[config] ?? EXPLAIN.Single, colors.muted, "small"));
    spec.turbos.forEach((unit, i) => {
      explain.appendChild(
        stat(
          `Turbo ${i + 1}${unit.stage ? ` (${unit.stage} stage)` : ""}`,
          `PR ${(unit.prMax ?? 0).toFixed(1)}, ${unit.bearing ?? "?"} bearing, ${Fmt.thousands(unit.maxRpm ?? 0)} rpm max`,
        ),
      );
    });
    if (spec.isTurbo) {
      explain.appendChild(stat("Intercooler", `${((spec.intercooler.effectiveness ?? 0) * 100).toFixed(0)}% effective`));
      explain.appendChild(stat("Blow-off valve", spec.bov?.kind ?? "None"));
      if ((spec.bov?.kind ?? "None") === "None") {
        explain.appendChild(muted("No blow-off valve: lifting off at boost makes the compressor surge (flutter), which wears the turbo."));
      }
    }
    explain.appendChild(
      h(
        "div",
        { class: "legend" },
        (["air", "charge", "exhaust", "bypass", "vent"] as EdgeKind[]).map((k) => h("span", { class: "legend-item" }, h("span", { class: "swatch", style: { background: EDGE_COLORS[k] } }), k)),
      ),
    );
    body.appendChild(explain);
  };

  const refresh = (): void => {
    const info = focusedBuild(state);
    if (!info || !info.spec) {
      currentKey = "";
      clear(body);
      body.appendChild(empty("Select or create a build first.", "Builds", () => ctx.open("builds")));
      return;
    }
    const key =
      info.engine.id +
      "|" +
      Object.keys(info.build.installed)
        .sort()
        .map((k) => `${k}=${info.build.installed[k]}`)
        .join(",");
    if (key !== currentKey || body.childElementCount === 0) {
      currentKey = key;
      draw(info.engine, info.spec);
    }
  };

  const panel: Panel = {
    id: "turbo",
    title: "Airflow & turbo",
    el: root,
    refresh,
    step: (dt) => {
      const t = state.telemetry();
      const units = ctx.units();
      const running = t?.running === true;
      const map = t?.map ?? Units.P_ATM;
      const boost = Math.max(0, map - Units.P_ATM);
      const turbos = t?.turbos ?? [];
      const setText = (id: string, text: string): void => {
        const el = values.get(id);
        if (el && el.textContent !== text) el.textContent = text;
      };
      setText("filter", running ? Fmt.percent(t?.throttle ?? 0) + " pedal" : "");
      setText("engine", running ? Fmt.rpm(t?.rpm ?? 0) : "stopped");
      setText("throttle", running ? (boost > 1 ? Fmt.boost(boost, units) : `${(map).toFixed(0)} kPa`) : "");
      setText("ic", Fmt.temp(t?.chargeTemp ?? 25, units));
      const speed = (i: number): string => (turbos[i] !== undefined ? Fmt.percent(turbos[i]) + " speed" : "");
      setText("comp1", (t?.surge ?? 0) > 0.2 ? "SURGE" : speed(0));
      setText("comp2", speed(1));
      setText("turb1", speed(0));
      setText("turb2", speed(1));
      setText("headers", Fmt.temp(t?.egt ?? 20, units));
      setText("manifold", Fmt.temp(t?.egt ?? 20, units));
      setText("wastegate", Fmt.percent(t?.wastegate ?? 0) + " open");
      setText("bov", (t?.bov ?? 0) > 0.05 ? "venting" : "closed");
      setText("screamer", (t?.wastegate ?? 0) > 0.05 ? "venting" : "");
      // Flow speed follows engine air flow (RPM x manifold pressure).
      const flow = running ? Math.min(3, Math.max(0.05, ((t?.rpm ?? 0) / 7000) * (map / Units.P_ATM))) : 0;
      for (const dot of dots) {
        let rate = flow;
        if (dot.edge.kind === "bypass") rate *= t?.wastegate ?? 0;
        else if (dot.edge.kind === "vent") rate *= (t?.bov ?? 0) + (t?.wastegate ?? 0) * 0.5;
        dot.phase = (dot.phase + dt * rate * 0.8) % 1;
        const visible = rate > 0.01;
        dot.el.style.display = visible ? "" : "none";
        if (visible) {
          dot.el.setAttribute("cx", (dot.a[0] + (dot.b[0] - dot.a[0]) * dot.phase).toFixed(1));
          dot.el.setAttribute("cy", (dot.a[1] + (dot.b[1] - dot.a[1]) * dot.phase).toFixed(1));
        }
      }
    },
    watches: set("builds", "activeBuild", "focus"),
    closed: () => {
      currentKey = "";
    },
  };
  return panel;
}
