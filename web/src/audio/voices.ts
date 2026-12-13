// Game-data side of the synthesiser: each engine's voice (firing angles and
// banks from the engine geometry, RPM range, voicing) and the catalogue of
// every sound region, computed without rendering anything.

import { ENGINES, getEngine, type EngineDef } from "../data/engines";
import { derive } from "../sim/buildModel";
import * as Geo from "../view/engineGeometry";
import { effectJobs, engineJobs, type RegionInfo, type VoiceData } from "./synth";

const voiceCache = new Map<string, VoiceData>();

/** Voice data of an engine in its stock form (firing from the engine geometry). */
export function voiceData(engineId: string): VoiceData | undefined {
  const hit = voiceCache.get(engineId);
  if (hit) return hit;
  const engine: EngineDef | undefined = getEngine(engineId);
  if (!engine) return undefined;
  const spec = derive(engine.id, engine.stock);
  const layout = Geo.layout(engine, spec);
  const data: VoiceData = {
    id: engine.id,
    fuel: engine.fuel,
    architecture: engine.architecture,
    turboConfig: spec.turboConfig,
    idleRpm: engine.idleRpm,
    redline: engine.redline,
    limiter: engine.limiter,
    valvesPerCylinder: engine.valvesPerCylinder || 0,
    timingDrive: engine.timingDrive || "",
    family: engine.sound.family,
    tone: engine.sound.tone ?? 0,
    idleLope: engine.sound.idleLope ?? 0.04,
    equalLengthFamily: engine.sound.equalLengthFamily,
    highCamFamily: engine.sound.highCamFamily,
    cylinders: Geo.cylinderList(layout).map((c) => ({ fire: c.fire, bank: c.bank })),
    rotors: Geo.rotorList(layout).map((r) => r.phase),
  };
  voiceCache.set(engineId, data);
  return data;
}

let catalogueCache: Map<string, RegionInfo> | undefined;

/** Every region the synthesiser can make (cheap: nothing is rendered). */
export function catalogue(): Map<string, RegionInfo> {
  if (catalogueCache) return catalogueCache;
  const map = new Map<string, RegionInfo>();
  for (const engine of ENGINES) {
    const d = voiceData(engine.id);
    if (!d) continue;
    for (const job of engineJobs(d)) map.set(job.info.key, job.info);
  }
  for (const job of effectJobs()) map.set(job.info.key, job.info);
  catalogueCache = map;
  return map;
}

export function regionInfo(key: string): RegionInfo | undefined {
  return catalogue().get(key);
}
