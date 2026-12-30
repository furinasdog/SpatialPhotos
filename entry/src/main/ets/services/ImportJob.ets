import { backgroundTaskManager } from '@kit.BackgroundTasksKit';
import { image } from '@kit.ImageKit';
import type { SpatialEngine } from 'libspatial.so';
import { Phase, estimatedFraction, photoProgress, totalProgress } from '../model/ImportPlan';

// The page owns each accepted image. Jobs hold no reference to it afterwards.
export class FrameSink {
  display?: (map: image.PixelMap, aspect: number, reveal: boolean) => void;
}

export class ImportMetrics {
  public phase: Phase;
  public percent: number;
  public index: number;
  public count: number;
  public factor: number;
  public estimate: boolean;
  public resolution: string;
  public style: string;

  constructor(phase: Phase, percent: number, index: number, count: number,
    factor: number, estimate: boolean, resolution: string, style: string) {
    this.phase = phase;
    this.percent = percent;
    this.index = index;
    this.count = count;
    this.factor = factor;
    this.estimate = estimate;
    this.resolution = resolution;
    this.style = style;
  }
}

// A transient task is a limited opportunity to finish. No network/data-transfer
// task is declared. At expiry the next stage (or native tile) waits for foreground.
class ProcessingScope {
  private current?: ImportJob;
  private request: number = -1;
  private foreground: boolean = true;

  attach(job: ImportJob): void {
    this.current = job;
    this.visibility(this.foreground);
  }

  detach(job: ImportJob): void {
    if (job !== this.current) return;
    this.current = undefined;
    this.cancelDelay();
  }

  private cancelDelay(): void {
    if (this.request < 0) return;
    const id = this.request;
    this.request = -1;
    try { backgroundTaskManager.cancelSuspendDelay(id); } catch {}
  }

  visibility(show: boolean): void {
    this.foreground = show;
    const job = this.current;
    if (!job) return;
    if (show) {
      this.cancelDelay();
      job.pause(false);
      return;
    }
    if (this.request >= 0) return;
    try {
      const info = backgroundTaskManager.requestSuspendDelay('完成当前空间照片的本地处理', () => {
        if (job !== this.current || this.foreground) return;
        job.pause(true);
        this.cancelDelay();
      });
      this.request = info.requestId;
      if (info.actualDelayTime <= 0 || this.request < 0) {
        job.pause(true);
        this.cancelDelay();
      }
    } catch {
      job.pause(true);
    }
  }
}

export const processingScope = new ProcessingScope();

export class ImportJob {
  cancelled: boolean = false;
  retain: boolean = false;
  phase: Phase = Phase.Staging;
  private amount: number = 0;
  private index: number = 0;
  private factor: number = 1;
  private resolution: string = '';
  private style: string = '';
  private engine?: SpatialEngine;
  private paused: boolean = false;
  private resume?: () => void;
  private timer: number = -1;
  private interrupt?: () => void;

  private count: number;
  private frames: FrameSink;
  private report: (update: ImportMetrics) => void;

  constructor(count: number, frames: FrameSink, report: (update: ImportMetrics) => void) {
    this.count = count;
    this.frames = frames;
    this.report = report;
  }

  async start(): Promise<SpatialEngine> {
    processingScope.attach(this);
    const spatial = (await import('libspatial.so')).default;
    this.check();
    spatial.setBackend(AppStorage.get<number>('backend') ?? 0);
    this.engine = spatial;
    spatial.pauseImport(this.paused);
    return spatial;
  }

  close(): void {
    processingScope.detach(this);
    this.engine = undefined;
    this.resume?.();
    this.interrupt?.();
  }

  pause(value: boolean): void {
    if (this.paused === value) return;
    this.paused = value;
    this.engine?.pauseImport(value);
    if (!value) this.resume?.();
  }

  abort(retain: boolean = false): void {
    this.retain = retain;
    if (this.cancelled) return;
    this.cancelled = true;
    this.engine?.cancelImport();
    this.close();
  }

  check(): void {
    if (this.cancelled) throw new Error('CANCELLED');
  }

  async gate(): Promise<void> {
    this.check();
    if (this.paused) {
      await new Promise<void>((resolve) => {
        this.resume = () => {
          this.resume = undefined;
          resolve();
        };
      });
    }
    this.check();
  }

  begin(index: number, count: number, factor: number, style: string): void {
    this.style = style;
    this.index = index;
    this.count = count;
    this.factor = factor;
    this.resolution = '';
    this.step(Phase.Reading);
  }

  step(phase: Phase, fraction: number = 0, estimate: boolean = false): void {
    this.check();
    this.phase = phase;
    const part = phase === Phase.Staging ? 100 * fraction : photoProgress(phase, this.factor, fraction);
    this.amount = Math.max(this.amount, totalProgress(phase, this.index, this.count, part));
    this.report(new ImportMetrics(phase, this.amount, this.index + 1, this.count,
      this.factor, estimate, this.resolution, this.style));
  }

  async monitor<T>(phase: Phase, action: () => Promise<T>, typical: number = 0): Promise<T> {
    await this.gate();
    this.step(phase, 0, typical > 0);
    const start = Date.now();
    const timer = setInterval(() => {
      if (this.cancelled || this.paused || !this.engine) return;
      if (phase === Phase.Upscale) this.step(phase, this.engine.enhanceProgress() / 1000);
      else if (phase === Phase.Base) this.step(phase, Math.max(0, this.engine.modelProgress() - 1) / 7);
      else this.step(phase, estimatedFraction(Date.now() - start, typical), true);
    }, 140);
    try {
      const output = await action();
      this.check();
      this.step(phase, 1);
      return output;
    } finally {
      clearInterval(timer);
    }
  }

  async present(map: image.PixelMap, reveal: boolean, resolution: string = ''): Promise<void> {
    let accepted = false;
    try {
      const size = (await map.getImageInfo()).size;
      this.check();
      this.resolution = resolution;
      if (this.frames.display) {
        this.frames.display(map, size.width / size.height, reveal);
        accepted = true;
      }
    } finally {
      if (!accepted) await map.release().catch(() => {});
    }
  }

  async linger(phase: Phase, ms: number): Promise<void> {
    this.step(phase);
    if (AppStorage.get<boolean>('foreground') === false) return;
    await new Promise<void>((resolve) => {
      const finish = (): void => {
        clearTimeout(this.timer);
        this.timer = -1;
        this.interrupt = undefined;
        resolve();
      };
      this.interrupt = finish;
      this.timer = setTimeout(finish, ms);
    });
    await this.gate();
  }
}
