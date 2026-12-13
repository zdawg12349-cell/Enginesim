// Small immutable 3D math types with the same conventions as the original
// model code, so the procedural engine builders port line by line:
//   V3  a vector
//   CF  a rigid frame: position plus a rotation whose columns are the
//       frame's Right (X), Up (Y) and Back (Z) axes. LookVector is -Z.
// Rendering converts a CF straight into a three.js Matrix4.

export class V3 {
  constructor(
    readonly x: number,
    readonly y: number,
    readonly z: number,
  ) {}

  static readonly zero = new V3(0, 0, 0);
  static readonly one = new V3(1, 1, 1);
  static readonly X = new V3(1, 0, 0);
  static readonly Y = new V3(0, 1, 0);
  static readonly Z = new V3(0, 0, 1);

  add(o: V3): V3 {
    return new V3(this.x + o.x, this.y + o.y, this.z + o.z);
  }
  sub(o: V3): V3 {
    return new V3(this.x - o.x, this.y - o.y, this.z - o.z);
  }
  mul(s: number): V3 {
    return new V3(this.x * s, this.y * s, this.z * s);
  }
  div(s: number): V3 {
    return new V3(this.x / s, this.y / s, this.z / s);
  }
  neg(): V3 {
    return new V3(-this.x, -this.y, -this.z);
  }
  dot(o: V3): number {
    return this.x * o.x + this.y * o.y + this.z * o.z;
  }
  cross(o: V3): V3 {
    return new V3(this.y * o.z - this.z * o.y, this.z * o.x - this.x * o.z, this.x * o.y - this.y * o.x);
  }
  get magnitude(): number {
    return Math.sqrt(this.x * this.x + this.y * this.y + this.z * this.z);
  }
  /** Unit vector (the zero vector stays zero). */
  get unit(): V3 {
    const m = this.magnitude;
    return m > 0 ? this.div(m) : V3.zero;
  }
  lerp(o: V3, t: number): V3 {
    return new V3(this.x + (o.x - this.x) * t, this.y + (o.y - this.y) * t, this.z + (o.z - this.z) * t);
  }
  /** Component-wise product. */
  scale(o: V3): V3 {
    return new V3(this.x * o.x, this.y * o.y, this.z * o.z);
  }
  equals(o: V3, eps = 0): boolean {
    return Math.abs(this.x - o.x) <= eps && Math.abs(this.y - o.y) <= eps && Math.abs(this.z - o.z) <= eps;
  }
  isFinite(): boolean {
    return Number.isFinite(this.x) && Number.isFinite(this.y) && Number.isFinite(this.z);
  }
}

export const v3 = (x: number, y: number, z: number): V3 => new V3(x, y, z);

/** Rotation stored row-major: r[row*3+col]; columns are the X, Y, Z axes. */
type Rot = readonly [number, number, number, number, number, number, number, number, number];

const IDENTITY: Rot = [1, 0, 0, 0, 1, 0, 0, 0, 1];

function mulRot(a: Rot, b: Rot): Rot {
  const out = new Array<number>(9);
  for (let i = 0; i < 3; i++) {
    for (let j = 0; j < 3; j++) {
      out[i * 3 + j] = a[i * 3] * b[j] + a[i * 3 + 1] * b[3 + j] + a[i * 3 + 2] * b[6 + j];
    }
  }
  return out as unknown as Rot;
}

function rotApply(r: Rot, v: V3): V3 {
  return new V3(
    r[0] * v.x + r[1] * v.y + r[2] * v.z,
    r[3] * v.x + r[4] * v.y + r[5] * v.z,
    r[6] * v.x + r[7] * v.y + r[8] * v.z,
  );
}

function transpose(r: Rot): Rot {
  return [r[0], r[3], r[6], r[1], r[4], r[7], r[2], r[5], r[8]];
}

export class CF {
  private constructor(
    readonly p: V3,
    readonly r: Rot,
  ) {}

  static readonly identity = new CF(V3.zero, IDENTITY);

  /** A frame at a position with no rotation. */
  static at(x: number | V3, y?: number, z?: number): CF {
    if (x instanceof V3) return new CF(x, IDENTITY);
    return new CF(new V3(x, y ?? 0, z ?? 0), IDENTITY);
  }

  /** Frame from its axes (columns). vZ defaults to vX x vY. */
  static fromMatrix(p: V3, vX: V3, vY: V3, vZ?: V3): CF {
    const z = vZ ?? vX.cross(vY);
    return new CF(p, [vX.x, vY.x, z.x, vX.y, vY.y, z.y, vX.z, vY.z, z.z]);
  }

  /** Frame at `at` whose LookVector points toward `target`. */
  static lookAt(at: V3, target: V3, up: V3 = V3.Y): CF {
    const look = target.sub(at).unit;
    if (look.magnitude === 0) return CF.at(at);
    // Looking straight along `up` leaves no right vector to pick: the X axis
    // and then the Y axis stand in for `up`, as Roblox does.
    let right = look.cross(up);
    if (right.magnitude < 1e-12) right = look.cross(V3.X);
    if (right.magnitude < 1e-12) right = look.cross(V3.Y);
    right = right.unit;
    const upv = right.cross(look).unit;
    return CF.fromMatrix(at, right, upv, look.neg());
  }

  /** Rotation Rx(rx) * Ry(ry) * Rz(rz). */
  static angles(rx: number, ry: number, rz: number): CF {
    const cx = Math.cos(rx);
    const sx = Math.sin(rx);
    const cy = Math.cos(ry);
    const sy = Math.sin(ry);
    const cz = Math.cos(rz);
    const sz = Math.sin(rz);
    const Rx: Rot = [1, 0, 0, 0, cx, -sx, 0, sx, cx];
    const Ry: Rot = [cy, 0, sy, 0, 1, 0, -sy, 0, cy];
    const Rz: Rot = [cz, -sz, 0, sz, cz, 0, 0, 0, 1];
    return new CF(V3.zero, mulRot(mulRot(Rx, Ry), Rz));
  }

  /** Right-handed rotation by `angle` about `axis`. */
  static fromAxisAngle(axis: V3, angle: number): CF {
    const a = axis.unit;
    const c = Math.cos(angle);
    const s = Math.sin(angle);
    const t = 1 - c;
    const { x, y, z } = a;
    return new CF(V3.zero, [
      t * x * x + c,
      t * x * y - s * z,
      t * x * z + s * y,
      t * x * y + s * z,
      t * y * y + c,
      t * y * z - s * x,
      t * x * z - s * y,
      t * y * z + s * x,
      t * z * z + c,
    ]);
  }

  get position(): V3 {
    return this.p;
  }
  get rightVector(): V3 {
    return new V3(this.r[0], this.r[3], this.r[6]);
  }
  get upVector(): V3 {
    return new V3(this.r[1], this.r[4], this.r[7]);
  }
  get backVector(): V3 {
    return new V3(this.r[2], this.r[5], this.r[8]);
  }
  get lookVector(): V3 {
    return new V3(-this.r[2], -this.r[5], -this.r[8]);
  }

  /** Composition: this * o. */
  mul(o: CF): CF {
    return new CF(this.p.add(rotApply(this.r, o.p)), mulRot(this.r, o.r));
  }

  /** Translated by a world-space vector (cf + v). */
  add(v: V3): CF {
    return new CF(this.p.add(v), this.r);
  }

  pointToWorld(v: V3): V3 {
    return this.p.add(rotApply(this.r, v));
  }

  vectorToWorld(v: V3): V3 {
    return rotApply(this.r, v);
  }

  inverse(): CF {
    const rt = transpose(this.r);
    return new CF(rotApply(rt, this.p).neg(), rt);
  }

  /** Same position, rotation only. */
  rotation(): CF {
    return new CF(V3.zero, this.r);
  }

  /** Interpolates position linearly and rotation along the shortest arc. */
  lerp(o: CF, t: number): CF {
    if (t <= 0) return this;
    if (t >= 1) return o;
    const qa = toQuat(this.r);
    const qb = toQuat(o.r);
    return new CF(this.p.lerp(o.p, t), fromQuat(slerp(qa, qb, t)));
  }

  /** Column-major 4x4 array (three.js Matrix4.fromArray order). */
  toArray(out: number[] | Float32Array = new Array<number>(16), scale?: V3): number[] | Float32Array {
    const r = this.r;
    const sx = scale ? scale.x : 1;
    const sy = scale ? scale.y : 1;
    const sz = scale ? scale.z : 1;
    out[0] = r[0] * sx;
    out[1] = r[3] * sx;
    out[2] = r[6] * sx;
    out[3] = 0;
    out[4] = r[1] * sy;
    out[5] = r[4] * sy;
    out[6] = r[7] * sy;
    out[7] = 0;
    out[8] = r[2] * sz;
    out[9] = r[5] * sz;
    out[10] = r[8] * sz;
    out[11] = 0;
    out[12] = this.p.x;
    out[13] = this.p.y;
    out[14] = this.p.z;
    out[15] = 1;
    return out;
  }
}

type Quat = [number, number, number, number]; // x, y, z, w

function toQuat(r: Rot): Quat {
  const m00 = r[0];
  const m11 = r[4];
  const m22 = r[8];
  const trace = m00 + m11 + m22;
  let x: number;
  let y: number;
  let z: number;
  let w: number;
  if (trace > 0) {
    const s = 0.5 / Math.sqrt(trace + 1);
    w = 0.25 / s;
    x = (r[7] - r[5]) * s;
    y = (r[2] - r[6]) * s;
    z = (r[3] - r[1]) * s;
  } else if (m00 > m11 && m00 > m22) {
    const s = 2 * Math.sqrt(1 + m00 - m11 - m22);
    w = (r[7] - r[5]) / s;
    x = 0.25 * s;
    y = (r[1] + r[3]) / s;
    z = (r[2] + r[6]) / s;
  } else if (m11 > m22) {
    const s = 2 * Math.sqrt(1 + m11 - m00 - m22);
    w = (r[2] - r[6]) / s;
    x = (r[1] + r[3]) / s;
    y = 0.25 * s;
    z = (r[5] + r[7]) / s;
  } else {
    const s = 2 * Math.sqrt(1 + m22 - m00 - m11);
    w = (r[3] - r[1]) / s;
    x = (r[2] + r[6]) / s;
    y = (r[5] + r[7]) / s;
    z = 0.25 * s;
  }
  return [x, y, z, w];
}

function fromQuat(q: Quat): Rot {
  const [x, y, z, w] = q;
  const n = Math.hypot(x, y, z, w) || 1;
  const X = x / n;
  const Y = y / n;
  const Z = z / n;
  const W = w / n;
  return [
    1 - 2 * (Y * Y + Z * Z),
    2 * (X * Y - Z * W),
    2 * (X * Z + Y * W),
    2 * (X * Y + Z * W),
    1 - 2 * (X * X + Z * Z),
    2 * (Y * Z - X * W),
    2 * (X * Z - Y * W),
    2 * (Y * Z + X * W),
    1 - 2 * (X * X + Y * Y),
  ];
}

function slerp(a: Quat, b: Quat, t: number): Quat {
  let [bx, by, bz, bw] = b;
  let cos = a[0] * bx + a[1] * by + a[2] * bz + a[3] * bw;
  if (cos < 0) {
    cos = -cos;
    bx = -bx;
    by = -by;
    bz = -bz;
    bw = -bw;
  }
  if (cos > 0.9995) {
    return [a[0] + (bx - a[0]) * t, a[1] + (by - a[1]) * t, a[2] + (bz - a[2]) * t, a[3] + (bw - a[3]) * t];
  }
  const theta = Math.acos(cos);
  const sin = Math.sin(theta);
  const wa = Math.sin((1 - t) * theta) / sin;
  const wb = Math.sin(t * theta) / sin;
  return [a[0] * wa + bx * wb, a[1] * wa + by * wb, a[2] * wa + bz * wb, a[3] * wa + bw * wb];
}

export const rad = (deg: number): number => (deg * Math.PI) / 180;
export const deg = (r: number): number => (r * 180) / Math.PI;
