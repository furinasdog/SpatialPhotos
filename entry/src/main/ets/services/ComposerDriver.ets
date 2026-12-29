import { displaySync } from '@kit.ArkGraphics2D';
import { systemDateTime } from '@kit.BasicServicesKit';
import { vibrator } from '@kit.SensorServiceKit';
import { CardPose, ComposerMotion, Interaction, Quality } from '../model/ComposerMotion';

// Both BaseEvent and HistoricalPoint use nanoseconds since boot. Some devices
// omit the timestamp for synthetic touch events, so keep a monotonic fallback.
function sampleSeconds(point: BaseEvent | HistoricalPoint): number {
  if (Number.isFinite(point.timestamp) && point.timestamp > 0) return point.timestamp * 1e-9;
  try {
    return systemDateTime.getUptime(systemDateTime.TimeType.ACTIVE, true) * 1e-9;
  } catch {
    return Date.now() * 0.001;
  }
}

// Input sampling has a separate clock from drawing. A frame only publishes one
// snapshot, even if the screen reported several touch points in between.
export class ComposerDriver {
  private readonly motion: ComposerMotion = new ComposerMotion();
  private sync?: displaySync.DisplaySync;
  private fallback: number = -1;
  private active: boolean = false;
  private showing: boolean = false;
  private disposed: boolean = false;
  private loaded: boolean = false;
  private last: number = 0;
  private lastFeel: number = 0;
  private supportsHaptic?: boolean;
  private finger: number = -1;
  private highRate: boolean = false;
  private height: number = 1;
  private complete: boolean = false;
  private paint: (pose: CardPose, elapsed: number) => void;
  private choose: (mode: Quality) => void;
  private leave: () => void;

  constructor(paint: (pose: CardPose, elapsed: number) => void, choose: (mode: Quality) => void, leave: () => void) {
    this.paint = paint;
    this.choose = choose;
    this.leave = leave;
  }

  configure(w: number, h: number, reduced: boolean): void {
    this.height = Math.max(1, h);
    this.motion.configure(w, reduced);
    if (this.loaded) this.paint(this.motion.pose(), 0);
    this.wake();
  }

  ready(): void {
    this.loaded = true;
    this.wake();
  }

  visible(show: boolean): void {
    this.showing = show;
    if (show) {
      this.wake();
    } else {
      this.finger = -1;
      this.motion.cancel();
      this.pause();
    }
  }

  resumeWork(mode: Quality): void {
    this.motion.resumeWork(mode);
    this.wake();
  }

  reoffer(): void {
    this.motion.cancel();
    this.motion.reoffer();
    if (this.motion.reduced) this.paint(this.motion.pose(), 0);
    this.wake();
  }

  finish(): void {
    this.motion.finish();
    this.wake();
  }

  private rate(high: boolean): void {
    if (this.highRate === high || !this.sync) return;
    this.highRate = high;
    try {
      // Request 60 Hz for refraction and hover. Dragging uses the fast range.
      if (high) this.sync.setExpectedFrameRateRange({ min: 60, expected: 120, max: 120 });
      else this.sync.setExpectedFrameRateRange({ min: 60, expected: 60, max: 60 });
    } catch {
      // On fixed-refresh panels the display compositor supplies the supported rate.
    }
  }

  private readonly frame = (info: displaySync.IntervalInfo): void => {
    const dt = this.last > 0 ? (info.timestamp - this.last) * 1e-9 : 1 / 60;
    this.last = info.timestamp;
    this.render(dt);
  };

  private render(dt: number): void {
    if (this.disposed || !this.active) return;
    const decision = this.motion.advance(dt);
    const pose = this.motion.pose();
    this.paint(pose, dt);
    if (decision !== Quality.None) this.choose(decision);
    if (pose.end > 0.992 && !this.complete) {
      this.complete = true;
      this.pause();
      this.leave();
      return;
    }
    this.rate(this.motion.state !== Interaction.Hover &&
      !(this.motion.state === Interaction.Working && pose.progress > 0.99));
    if (this.motion.reduced && this.motion.state !== Interaction.Sending) this.pause();
  }

  private wake(): void {
    if (this.disposed || !this.loaded || !this.showing || this.complete) return;
    this.rate(true);
    if (this.active) return;
    this.active = true;
    if (this.motion.reduced) {
      this.render(0);
      return;
    }
    try {
      if (!this.sync) {
        this.sync = displaySync.create();
        this.sync.on('frame', this.frame);
        this.rate(true);
      }
      this.sync.start();
    } catch {
      this.fallback = setInterval(() => this.render(1 / 60), 16);
    }
  }

  private pause(): void {
    if (!this.active) return;
    this.active = false;
    this.last = 0;
    clearInterval(this.fallback);
    this.fallback = -1;
    try { this.sync?.stop(); } catch {}
  }

  destroy(): void {
    this.disposed = true;
    this.pause();
    try { this.sync?.off('frame', this.frame); } catch {}
    this.sync = undefined;
  }

  private feel(): void {
    const now = Date.now();
    if (this.motion.reduced || now - this.lastFeel < 110) return;
    this.lastFeel = now;
    try {
      const effect = vibrator.HapticFeedback.EFFECT_SOFT;
      if (this.supportsHaptic === undefined) this.supportsHaptic = vibrator.isSupportEffectSync(effect);
      if (this.supportsHaptic) {
        vibrator.startVibration({ type: 'preset', effectId: effect }, { usage: 'touch' }).catch(() => {});
      }
    } catch {
      this.supportsHaptic = false;
    }
  }

  tap(mode: Quality): void {
    if (!this.loaded || this.disposed || this.finger !== -1 || !this.showing) return;
    this.motion.tap(mode);
    this.feel();
    this.wake();
  }

  touch(event: TouchEvent): void {
    if (!this.loaded || this.disposed || !this.showing) return;
    if (event.type === TouchType.Cancel) {
      this.finger = -1;
      this.motion.cancel();
      this.wake();
      return;
    }
    // Samples carry the device's own monotonic time. JS queue latency must not
    // turn slow drags into accidental flicks when the renderer is busy.
    const t = sampleSeconds(event);
    const points = event.changedTouches;
    if (points.length === 0) {
      if (event.type === TouchType.Up && this.finger !== -1 && !event.touches.length) {
        this.finger = -1;
        this.motion.release(t);
        this.wake();
      }
      return;
    }
    if (event.type === TouchType.Down) {
      const p = points[0];
      if (this.finger === -1 && this.motion.begin(p.windowX, p.windowY, t, (p.y / this.height - 0.5) * 2)) {
        this.finger = p.id;
        this.wake();
      }
      return;
    }
    for (const p of points) {
      if (p.id !== this.finger) continue;
      if (event.type === TouchType.Move) {
        for (const previous of event.getHistoricalPoints()) {
          const input = previous.touchObject;
          if (input.id !== this.finger) continue;
          const at = sampleSeconds(previous);
          if (at < t) this.motion.sample(input.windowX, input.windowY, at);
        }
      }
      if (this.motion.move(p.windowX, p.windowY, t)) this.feel();
      if (event.type === TouchType.Up) {
        this.finger = -1;
        this.motion.release(t);
      }
      this.wake();
      break;
    }
  }
}
