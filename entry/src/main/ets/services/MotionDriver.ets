import { sensor } from '@kit.SensorServiceKit';
import { displaySync } from '@kit.ArkGraphics2D';
import { CameraSpring, Tilt, Quaternion, Vec } from '../model/Motion';

export class MotionDriver {
  private readonly spring: CameraSpring = new CameraSpring();
  private readonly tilt: Tilt = new Tilt();
  private clock?: displaySync.DisplaySync;
  private rendering: boolean = false;
  private highRate: boolean = false;
  private previous: number = 0;
  private coast: number = 0;
  private touching: boolean = false;
  private origin: Vec = new Vec();
  private sensing: boolean = false;
  private connected: boolean = false;
  private disposed: boolean = false;
  private timer: number = -1;
  reduced: boolean = false;

  private paint: (x: number, y: number) => void;
  private unavailable: () => void;

  constructor(paint: (x: number, y: number) => void, unavailable: () => void) {
    this.paint = paint;
    this.unavailable = unavailable;
  }

  private readonly frame = (info: displaySync.IntervalInfo): void => {
    if (!this.rendering || this.disposed) return;
    const dt = this.previous > 0 ? (info.timestamp - this.previous) * 1e-9 : 1 / 60;
    this.previous = info.timestamp;
    if (!this.touching && this.highRate) {
      this.coast += dt;
      if (this.coast > 0.36) this.setRate(false);
    }
    this.spring.step(dt, this.touching);
    this.paint(this.spring.x, this.spring.y);
    if (!this.spring.moving()) this.stopFrames();
  };

  private stopFrames(): void {
    if (this.rendering) {
      this.rendering = false;
      this.clock?.stop();
    }
    this.previous = 0;
  }

  private setRate(dragging: boolean): void {
    if (!this.clock) return;
    try {
      this.clock.setExpectedFrameRateRange({ min: 60, expected: dragging ? 120 : 60, max: dragging ? 120 : 60 });
      this.highRate = dragging;
    } catch {
      // The system chooses the available refresh rate on fixed-frequency panels.
    }
  }

  private move(x: number, y: number): void {
    if (this.disposed) return;
    this.spring.target(x, y);
    if (this.reduced) {
      this.stopFrames();
      this.spring.snap();
      this.paint(this.spring.x, this.spring.y);
      return;
    }
    if (this.rendering || !this.spring.moving()) return;
    try {
      if (!this.clock) {
        this.clock = displaySync.create();
        this.clock.on('frame', this.frame);
        this.setRate(this.touching);
      } else if (this.highRate !== this.touching) {
        this.setRate(this.touching);
      }
      this.rendering = true;
      this.clock.start();
    } catch {
      this.rendering = false;
      this.spring.snap();
      this.paint(this.spring.x, this.spring.y);
    }
  }

  private accept(): void {
    if (!this.sensing) return;
    if (!this.connected) {
      clearTimeout(this.timer);
      this.connected = true;
    }
    if (!this.touching) {
      const p = this.tilt.position();
      this.move(p.x, p.y);
    }
  }

  private readonly gyro = (s: sensor.GyroscopeResponse): void => {
    if (this.sensing && this.tilt.gyro(s.x, s.y, s.timestamp)) this.accept();
  };

  private readonly attitude = (s: sensor.RotationVectorResponse): void => {
    if (this.sensing && this.tilt.rotation(new Quaternion(s.x, s.y, s.z, s.w), s.timestamp)) this.accept();
  };

  listen(): void {
    if (this.sensing || this.disposed) return;
    this.tilt.reset();
    this.connected = false;
    this.sensing = true;
    let sources = 0;
    try {
      sensor.on(sensor.SensorId.GYROSCOPE, this.gyro, { interval: 16666667 });
      sources++;
    } catch {}
    try {
      sensor.on(sensor.SensorId.ROTATION_VECTOR, this.attitude, { interval: 33333333 });
      sources++;
    } catch {}
    this.timer = setTimeout(() => {
      if (this.sensing && !this.connected) {
        this.pause();
        this.unavailable();
      }
    }, sources > 0 ? 2200 : 0);
  }

  pause(): void {
    clearTimeout(this.timer);
    if (this.sensing) {
      this.sensing = false;
      try { sensor.off(sensor.SensorId.GYROSCOPE, this.gyro); } catch {}
      try { sensor.off(sensor.SensorId.ROTATION_VECTOR, this.attitude); } catch {}
    }
    this.touching = false;
    if (this.highRate) this.setRate(false);
    this.stopFrames();
  }

  center(): void {
    this.tilt.reset();
    this.touching = false;
    this.move(0, 0);
  }

  startDrag(): void {
    this.coast = 0;
    this.touching = true;
    if (!this.highRate) this.setRate(true);
    this.origin = new Vec(this.spring.x, this.spring.y);
  }

  drag(dx: number, dy: number, range: number): void {
    if (!this.touching) return;
    this.move(this.origin.x + dx / range, this.origin.y + dy / range);
  }

  endDrag(vx: number, vy: number, range: number): void {
    if (!this.touching) return;
    this.touching = false;
    this.spring.release(vx / range, vy / range);
    const target = this.sensing ? this.tilt.position() : new Vec(this.spring.tx, this.spring.ty);
    this.move(target.x, target.y);
  }

  destroy(): void {
    this.disposed = true;
    this.pause();
    this.clock?.off('frame', this.frame);
    this.clock = undefined;
  }
}
