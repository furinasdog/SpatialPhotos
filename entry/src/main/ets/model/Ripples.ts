// One traveling crest refracts the texture, then a softer crest follows it.
// Both fall to zero with two continuous derivatives at their start and end.
export function smoothStep(t: number): number {
  const p = Math.max(0, Math.min(1, t));
  return p * p * p * (10 + p * (6 * p - 15));
}

export const REVEAL_SECONDS = 1.06;

export class Ripple {
  radius: number = 0;
  weight: number = 0;
  width: number = 1;

  set(t: number, distance: number, unit: number, strength: number, large: boolean): void {
    const phase = Math.min(1, Math.max(0, t));
    this.radius = distance * 1.15 * (large ? smoothStep(phase) : phase);
    this.width = unit * (large ? 0.305 : 0.244);
    this.weight = strength * smoothStep(phase / 0.21) * smoothStep((1 - phase) / 0.39);
  }

  bend(r: number): number {
    const x = (r - this.radius) / this.width;
    if (this.weight < 0.001 || x < -1 || x > 1) return 0;
    const y = 1 - x * x;
    return this.weight * x * y * y * y;
  }
}

export class Ripples {
  readonly side: number = 44;
  readonly points: number[] = new Array<number>(2 * (this.side + 1) * (this.side + 1));
  readonly first: Ripple = new Ripple();
  readonly second: Ripple = new Ripple();
  readonly front: Ripple = new Ripple();

  // The displacement is radial. Cache one quadrant of the undeformed grid,
  // then use symmetry to update four vertices from a single wave evaluation.
  private readonly half: number = this.side / 2;
  private readonly radii = new Float64Array((this.half + 1) * (this.half + 1));
  private readonly offsets = new Float64Array(this.radii.length * 2);
  private readonly factors = new Float64Array(this.radii.length);
  private width: number = 0;
  private height: number = 0;

  private arrange(w: number, h: number): void {
    this.width = w;
    this.height = h;
    const unit = Math.min(w, h);
    let n = 0;
    for (let y = 0; y <= this.half; ++y) {
      const dy = y * h / this.side;
      for (let x = 0; x <= this.half; ++x, ++n) {
        const dx = x * w / this.side;
        const r = Math.sqrt(dx * dx + dy * dy);
        this.offsets[n * 2] = dx;
        this.offsets[n * 2 + 1] = dy;
        this.radii[n] = r;
        const edge = smoothStep(Math.min(w * 0.5 - dx, h * 0.5 - dy) / (unit * 0.168));
        this.factors[n] = edge * unit / Math.max(unit * 0.14, r);
      }
    }
  }

  update(w: number, h: number, seconds: number, intensity: number, reveal: number): void {
    const unit = Math.min(w, h);
    const corner = Math.hypot(w, h) * 0.5;
    const phase = seconds / 2.45;
    const light = intensity * (1 - smoothStep(reveal * 3));
    this.first.set(phase % 1, corner, unit, light, false);
    this.second.set((phase + 0.5) % 1, corner, unit, light, false);
    this.front.set(reveal, corner, unit, 1, true);
    if (this.width !== w || this.height !== h) this.arrange(w, h);
    const pitch = 2 * (this.side + 1);
    const cx = w * 0.5;
    const cy = h * 0.5;
    const half = this.half;
    const pts = this.points;
    const showing = this.front.weight > 0.001;
    const a = this.first.weight > 0.001;
    const b = this.second.weight > 0.001;
    let i = 0;
    for (let row = 0; row <= half; ++row) {
      const upper = pitch * (half - row) + 2 * half;
      const lower = pitch * (half + row) + 2 * half;
      for (let x = 0; x <= 2 * half; x += 2, ++i) {
        const r = this.radii[i];
        const factor = 1 + this.factors[i] * (0.181 * ((a ? this.first.bend(r) : 0) +
          (b ? this.second.bend(r) : 0)) + (showing ? 0.222 * this.front.bend(r) : 0));
        const dx = this.offsets[2 * i] * factor;
        const dy = this.offsets[2 * i + 1] * factor;
        pts[upper - x] = cx - dx;
        pts[lower - x] = cx - dx;
        pts[upper + x] = cx + dx;
        pts[lower + x] = cx + dx;
        pts[upper - x + 1] = cy - dy;
        pts[upper + x + 1] = cy - dy;
        pts[lower - x + 1] = cy + dy;
        pts[lower + x + 1] = cy + dy;
      }
    }
  }
}
