// Evaluates a mover to an engine-local frame for the current animation
// state. Shared by the builder (rest pose), the running animation and the
// install animation so they always agree.

import * as Geo from "./engineGeometry";
import type { Layout } from "./engineGeometry";
import { CF } from "./math3d";
import type { Mover } from "./parts";

export interface PoseState {
  /** crank, fan, turbo1.. (radians) */
  angles: Record<string, number>;
  /** throttle, wastegate, bov (0..1) */
  channels: Record<string, number>;
  camDuration: number;
}

export function newState(): PoseState {
  return { angles: { crank: 0, fan: 0 }, channels: { throttle: 0, wastegate: 0, bov: 0 }, camDuration: 1 };
}

export function of(g: Layout, mover: Mover, home: CF, state: PoseState): CF {
  switch (mover.kind) {
    case "spin": {
      const angle = (state.angles[mover.source] ?? 0) * mover.ratio + (mover.phase ?? 0);
      const c = mover.center;
      return CF.at(c).mul(CF.fromAxisAngle(mover.axis, -angle)).mul(CF.at(c.neg())).mul(home);
    }
    case "piston":
      return Geo.pistonCFrame(g, g.cylinders[mover.cyl], state.angles.crank ?? 0).mul(mover.offset);
    case "rod":
      return Geo.rodCFrame(g, g.cylinders[mover.cyl], state.angles.crank ?? 0)[0].mul(mover.offset);
    case "valve": {
      const c = g.cylinders[mover.cyl];
      const lift = Geo.valveLift(c, state.angles.crank ?? 0, mover.exhaust, state.camDuration);
      return home.add(mover.dir.mul(mover.lift * lift));
    }
    case "rotor": {
      const [centre, angle] = Geo.rotorPose(g, g.rotors[mover.rotor], state.angles.crank ?? 0);
      return CF.at(centre).mul(Geo.spinZ(angle)).mul(mover.offset);
    }
    case "channel": {
      const v = state.channels[mover.channel] ?? 0;
      if (mover.slide) return home.add(mover.slide.mul(v));
      const c = mover.center as NonNullable<typeof mover.center>;
      return CF.at(c)
        .mul(CF.fromAxisAngle(mover.axis as NonNullable<typeof mover.axis>, (mover.angle ?? 0) * v))
        .mul(CF.at(c.neg()))
        .mul(home);
    }
  }
}

const REST = newState();

/** Rest pose (crank angle 0, everything closed) used as a part's `home`. */
export function rest(g: Layout, mover: Mover, home: CF): CF {
  return of(g, mover, home, REST);
}
