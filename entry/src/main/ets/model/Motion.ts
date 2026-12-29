// Pure camera math shared with the host tests. Sensor time is monotonic, in nanoseconds.
export class Vec {
  constructor(public x: number = 0, public y: number = 0) {}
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
  x: number = 0;
  y: number = 0;
  vx: number = 0;
  vy: number = 0;
  tx: number = 0;
  ty: number = 0;

  target(x: number, y: number): void {
    this.tx = limit(x);
    this.ty = limit(y);
  }

  release(vx: number, vy: number): void {
    this.vx = limit(vx, 7);
    this.vy = limit(vy, 7);
  }

  snap(): void {
    this.x = this.tx;
    this.y = this.ty;
    this.vx = 0;
    this.vy = 0;
  }

  moving(): boolean {
    return Math.abs(this.tx - this.x) + Math.abs(this.ty - this.y) > 0.0008 ||
      Math.abs(this.vx) + Math.abs(this.vy) > 0.012;
  }

  step(seconds: number, touching: boolean): void {
    // Bounded substeps give a consistent underdamped release on 60/90/120 Hz displays.
    const duration = Math.max(0, Math.min(seconds, 0.05));
    const steps = Math.max(1, Math.ceil(duration * 180));
    const dt = duration / steps;
    const omega = touching ? 48 : 22;
    const damping = 2 * omega * (touching ? 0.84 : 0.64);
    for (let i = 0; i < steps; i++) {
      this.vx += ((this.tx - this.x) * omega * omega - damping * this.vx) * dt;
      this.vy += ((this.ty - this.y) * omega * omega - damping * this.vy) * dt;
      this.x = limit(this.x + this.vx * dt);
      this.y = limit(this.y + this.vy * dt);
    }
    if (!this.moving()) this.snap();
  }
}
