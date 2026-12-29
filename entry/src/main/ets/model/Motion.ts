import { Spring } from './Kinetics.ts';

// Pure camera math shared with the host tests. Sensor time is monotonic, in nanoseconds.
export class Vec {
  constructor(public x: number = 0, public y: number = 0) {}
}

// The camera publishes one x/y pair per frame directly to its surfaces. Slider,
// buttons, route and framing state do not depend on live sensor coordinates.
export class CameraFrames {
  private horizontal: number = 0;
  private vertical: number = 0;
  private readonly listeners: Set<(x: number, y: number) => void> = new Set();

  get x(): number { return this.horizontal; }
  get y(): number { return this.vertical; }

  readonly move = (x: number, y: number): void => {
    if (!Number.isFinite(x) || !Number.isFinite(y) || (this.x === x && this.y === y)) return;
    this.horizontal = x;
    this.vertical = y;
    for (const listener of this.listeners) listener(x, y);
  };

  attach(listener: (x: number, y: number) => void): void {
    if (this.listeners.has(listener)) return;
    this.listeners.add(listener);
    listener(this.x, this.y);
  }

  detach(listener: (x: number, y: number) => void): void {
    this.listeners.delete(listener);
  }
}

export class Quaternion {
  constructor(public x: number, public y: number, public z: number, public w: number) {}
}

function limit(value: number, max: number = 1): number {
  return Math.max(-max, Math.min(max, value));
}

function dead(value: number): number {
  const magnitude = Math.max(0, Math.abs(value) - 0.008);
  return Math.sign(value) * Math.tanh(magnitude * 4.1);
}

export class Tilt {
  private reference?: Quaternion;
  private lastGyro: number = 0;
  private lastPose: number = 0;
  private dx: number = 0;
  private dy: number = 0;

  reset(): void {
    this.reference = undefined;
    this.lastGyro = 0;
    this.lastPose = 0;
    this.dx = 0;
    this.dy = 0;
  }

  rotation(q: Quaternion, now: number): boolean {
    const n = Math.sqrt(q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w);
    if (!Number.isFinite(n) || n < 0.1 || !Number.isFinite(now) || now <= this.lastPose) return false;
    const curr = new Quaternion(q.x / n, q.y / n, q.z / n, q.w / n);
    if (!this.reference || now - this.lastPose > 700000000) {
      this.reference = curr;
      this.dx = 0;
      this.dy = 0;
    }
    const b = this.reference;
    // Project the rotated screen normal onto the calibration axes. Unlike Euler differences,
    // this stays continuous near vertical portraits, through wraparound and when q changes sign.
    const x = b.w * curr.x - b.x * curr.w - b.y * curr.z + b.z * curr.y;
    const y = b.w * curr.y + b.x * curr.z - b.y * curr.w - b.z * curr.x;
    const z = b.w * curr.z - b.x * curr.y + b.y * curr.x - b.z * curr.w;
    const w = b.w * curr.w + b.x * curr.x + b.y * curr.y + b.z * curr.z;
    const gain = now - this.lastGyro < 100000000 && this.lastGyro > 0 ? 0.22 : 0.72;
    this.dx += (2 * (x * z + w * y) - this.dx) * gain;
    this.dy += (2 * (w * x - y * z) - this.dy) * gain;
    this.lastPose = now;
    return true;
  }

  gyro(wx: number, wy: number, now: number): boolean {
    if (!Number.isFinite(wx) || !Number.isFinite(wy) || !Number.isFinite(now) || now <= this.lastGyro) return false;
    const dt = (now - this.lastGyro) * 1e-9;
    const hadSample = this.lastGyro > 0;
    this.lastGyro = now;
    if (!hadSample || dt > 0.15) return true;
    const decay = this.lastPose > 0 && now - this.lastPose < 150000000 ? 1 : Math.exp(-dt / 2.8);
    this.dx = limit(this.dx * decay + (Math.abs(wy) > 0.008 ? wy * dt : 0), 0.60);
    this.dy = limit(this.dy * decay + (Math.abs(wx) > 0.008 ? wx * dt : 0), 0.60);
    return true;
  }

  position(): Vec {
    return new Vec(dead(this.dx), dead(this.dy));
  }
}

export class CameraSpring {
  private horizontal: Spring = new Spring();
  private vertical: Spring = new Spring();
  tx: number = 0;
  ty: number = 0;

  get x(): number { return limit(this.horizontal.value); }
  get y(): number { return limit(this.vertical.value); }
  get vx(): number { return this.horizontal.speed; }
  get vy(): number { return this.vertical.speed; }

  target(x: number, y: number): void {
    if (Number.isFinite(x) && Number.isFinite(y)) {
      this.tx = limit(x);
      this.ty = limit(y);
    }
  }

  release(vx: number, vy: number): void {
    this.horizontal.carry(limit(limit(vx, 7) - this.vx, 7));
    this.vertical.carry(limit(limit(vy, 7) - this.vy, 7));
  }

  snap(): void {
    this.horizontal.snap(this.tx);
    this.vertical.snap(this.ty);
  }

  moving(): boolean {
    return this.horizontal.moving(this.tx) || this.vertical.moving(this.ty);
  }

  step(seconds: number, touching: boolean): void {
    // The same analytic response drives the preview and the import card.
    // Bound only the rendered pose, so the spring can finish at the edge.
    const dt = Math.min(seconds, 0.05);
    const response = 2 * Math.PI / (touching ? 54 : 22);
    const damping = touching ? 0.84 : 0.64;
    this.horizontal.step(this.tx, dt, response, damping);
    this.vertical.step(this.ty, dt, response, damping);
    if (!this.moving()) this.snap();
  }
}
