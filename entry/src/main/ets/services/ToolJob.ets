import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { image } from '@kit.ImageKit';
import { BITMAP_AREA, BITMAP_EDGE, superSize, enhancementBudget } from '../model/Photo';
import { estimatedFraction } from '../model/ImportPlan';
import { requireBudget } from './Capacity';
import { openPhoto, packJPEG, readPixels } from './Images';
import { FrameSink, ImportJob } from './ImportJob';
import { makeFolder } from './Sharing';
import { Source } from './Sources';

export class ToolResult {
  folder: string;
  path: string;
  size: string;

  constructor(folder: string, size: string) {
    this.folder = folder;
    this.path = folder + '/result.jpg';
    this.size = size;
  }

  async discard(): Promise<void> {
    await fs.rmdir(this.folder).catch(() => {});
  }
}

export class ToolJob {
  private readonly task: ImportJob = new ImportJob(1, new FrameSink(), () => {});

  cancel(): void { this.task.abort(); }

  get stopped(): boolean { return this.task.cancelled; }

  async run(ctx: common.UIAbilityContext, src: Source, scale: number, strokes: ArrayBuffer,
    report: (progress: number) => void): Promise<ToolResult> {
    const limited = AppStorage.get<boolean>('limitSize') !== false;
    const w = src.width;
    const h = src.height;
    if (w * h > BITMAP_AREA || Math.max(w, h) > BITMAP_EDGE) throw new Error('SR_CAPACITY');
    requireBudget(scale === 1 ? 280 * 1024 * 1024 + 18 * w * h :
      enhancementBudget(w, h, superSize(w, h, scale, limited)));
    let folder = '';
    let complete = false;
    let result: image.PixelMap | undefined = undefined;
    let timer = -1;
    try {
      const engine = await this.task.start();
      await this.task.gate();
      const source = await openPhoto(ctx, src.uri, src.sample, BITMAP_EDGE, BITMAP_AREA);
      try {
        const pixels = await readPixels(source, BITMAP_AREA);
        await this.task.gate();
        const start = Date.now();
        let progress = 3;
        timer = setInterval(() => {
          if (this.stopped) return;
          const fraction = scale === 1 ? estimatedFraction(Date.now() - start, 8600) : engine.enhanceProgress() / 1000;
          progress = Math.max(progress, 3 + 92 * fraction);
          report(progress);
        }, 140);
        result = scale === 1 ?
          await engine.erase(pixels.bgra, pixels.w, pixels.h, strokes, ctx.resourceManager) :
          await engine.enhance(pixels.bgra, pixels.w, pixels.h, scale, limited, ctx.resourceManager);
      } finally {
        clearInterval(timer);
        await source.release();
      }
      await this.task.gate();
      report(96);
      const size = (await result.getImageInfo()).size;
      folder = await makeFolder(ctx);
      const output = new ToolResult(folder, size.width + ' × ' + size.height);
      await packJPEG(output.path, result, 97);
      await this.task.gate();
      complete = true;
      return output;
    } finally {
      this.task.close();
      if (result) await result.release().catch(() => {});
      if (folder && !complete) await fs.rmdir(folder).catch(() => {});
    }
  }
}
