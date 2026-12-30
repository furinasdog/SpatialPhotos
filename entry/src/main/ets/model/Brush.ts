// Store line segments, not a screen-sized mask. The same normalized path drives
// the live overlay and native compositing after EXIF orientation has been applied.
export class Brush {
  private segments: number[] = [];
  private offsets: number[] = [];
  private drawing: boolean = false;

  get count(): number { return this.offsets.length; }
  get length(): number { return this.segments.length; }
  get full(): boolean { return this.length >= 16384 * 5; }
  value(i: number): number { return this.segments[i]; }
  buffer(): ArrayBuffer { return new Float32Array(this.segments).buffer as ArrayBuffer; }

  begin(x: number, y: number, radius: number): void {
    this.end();
    if (this.full || !(radius > 0 && radius <= 0.25)) return;
    this.offsets.push(this.length);
    this.drawing = true;
    x = this.bound(x);
    y = this.bound(y);
    this.segments.push(x, y, x, y, radius);
  }

  move(x: number, y: number): void {
    if (!this.drawing || this.full) return;
    const i = this.length;
    const px = this.segments[i - 3];
    const py = this.segments[i - 2];
    x = this.bound(x);
    y = this.bound(y);
    if (x === px && y === py) return;
    this.segments.push(px, py, x, y, this.segments[i - 1]);
  }

  end(): void { this.drawing = false; }

  undo(): void {
    this.end();
    const index = this.offsets.pop();
    if (index !== undefined) this.segments.length = index;
  }

  clear(): void {
    this.end();
    this.offsets = [];
    this.segments = [];
  }

  private bound(value: number): number {
    return Math.max(0, Math.min(1, value));
  }
}
