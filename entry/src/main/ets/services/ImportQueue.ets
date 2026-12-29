import { fileIo as fs } from '@kit.CoreFileKit';
import { hidebug } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import type { SpatialEngine } from 'libspatial.so';
import { MAX_AREA, MAX_EDGE, BITMAP_EDGE, BITMAP_AREA, Photo, fromDirectory, validDepthSize, superSize, enhancementBudget } from '../model/Photo';
import { Quality } from '../model/ComposerMotion';
import { ImportPlan, Phase } from '../model/ImportPlan';
import { openMap, packJPEG, readPixels } from './Images';
import { PhotoLibrary } from './PhotoLibrary';
import { ImportJob } from './ImportJob';
import { Source, originalName, preserve, writeBinary, inspect } from './Sources';

const QUEUED = /^\.queued_[0-9]{13}_[0-9]{6}_[124]_[fq]u?$/;

class Pending {
  public folder: string;
  public path: string;
  public factor: number;
  public quality: Quality;
  public limited: boolean;

  constructor(folder: string, path: string, factor: number, quality: Quality, limited: boolean) {
    this.folder = folder;
    this.path = path;
    this.factor = factor;
    this.quality = quality;
    this.limited = limited;
  }
}

function key(): string {
  return Date.now().toString() + '_' + Math.floor(100000 + Math.random() * 900000).toString();
}

export class ImportQueue {
  private items: Pending[] = [];
  private published: number = 0;
  private errors: number = 0;
  private reason: string = '';
  private oversized: number = 0;

  private library: PhotoLibrary;

  constructor(library: PhotoLibrary) {
    this.library = library;
  }

  get count(): number { return this.items.length; }
  get first(): string { return this.items.length ? this.items[0].path : ''; }
  get quality(): Quality { return this.items.length ? this.items[0].quality : Quality.None; }
  get failures(): number { return this.errors; }
  get succeeded(): number { return this.published; }
  get failure(): string { return this.reason; }
  get overLimit(): number { return this.oversized; }

  // No external file reference or timed picker grant is kept across launches.
  async recover(): Promise<void> {
    const names = (await fs.listFile(this.library.root)).filter((name: string) => QUEUED.test(name)).sort();
    for (const name of names) {
      const folder = this.library.root + '/' + name;
      const original = await originalName(folder);
      const parts = name.split('_');
      if (original === 'photo.jpg') continue;
      this.items.push(new Pending(folder, folder + '/' + original, Number(parts[3]),
        parts[4].startsWith('q') ? Quality.High : Quality.Fast, !parts[4].endsWith('u')));
    }
  }

  async discard(): Promise<void> {
    for (const item of this.items) await fs.rmdir(item.folder).catch(() => {});
    this.items = [];
  }

  private async stage(input: Source, factor: number, quality: Quality, job: ImportJob): Promise<void> {
    const token = key();
    const temp = this.library.root + '/.pending_' + token;
    const limited = AppStorage.get<boolean>('limitSize') !== false;
    const folder = this.library.root + '/.queued_' + token + '_' + factor + (quality === Quality.High ? '_q' : '_f') +
      (limited ? '' : 'u');
    await fs.mkdir(temp);
    try {
      const original = await preserve(this.library.ctx, input, temp);
      job.check();
      await fs.rename(temp, folder);
      this.items.push(new Pending(folder, folder + original.slice(temp.length), factor, quality, limited));
    } catch (error) {
      await fs.rmdir(temp).catch(() => {});
      throw error as Error;
    }
  }

  private async enhance(item: Pending, job: ImportJob, spatial: SpatialEngine): Promise<string> {
    const dst = item.folder + '/photo.jpg';
    const inspection = await inspect(item.path, 0);
    const w = inspection.width;
    const h = inspection.height;
    const target = superSize(w, h, item.factor, item.limited);
    const bytes = enhancementBudget(w, h, target);
    let budget = 512 * 1024 * 1024;
    try {
      const available = Number(hidebug.getSystemMemInfo().availableMem) * 1024;
      const rssLimit = Number(hidebug.getAppMemoryLimit().rssLimit) * 1024;
      const used = Number(hidebug.getAppNativeMemInfo().rss) * 1024;
      if (available > 0) budget = available * 0.56;
      if (rssLimit > 0) budget = Math.min(budget, (rssLimit - used) * 0.86);
    } catch {
      // Use a conservative memory budget if the device omits memory statistics.
    }
    if (bytes > budget) throw new Error('SR_CAPACITY');
    const source = await openMap(item.path, BITMAP_EDGE, BITMAP_AREA, true);
    let size = '';
    try {
      const p = await readPixels(source, BITMAP_AREA);
      const output = await job.monitor<image.PixelMap>(Phase.Upscale,
        () => spatial.enhance(p.bgra, p.w, p.h, item.factor, item.limited, this.library.ctx.resourceManager));
      try {
        const info = await output.getImageInfo();
        size = info.size.width + ' × ' + info.size.height;
        job.check();
        await packJPEG(dst, output, 97);
      } finally {
        await output.release();
      }
    } finally {
      await source.release();
    }
    await job.gate();
    await job.present(await openMap(dst, 1640, 1800000), true, size);
    // Includes a full second for the wave and several seconds of unobstructed detail.
    await job.linger(Phase.Enhanced, 3700);
    return dst;
  }

  private async depth(map: image.PixelMap, quality: Quality, job: ImportJob,
    spatial: SpatialEngine): Promise<ArrayBuffer> {
    const p = await readPixels(map);
    const resources = this.library.ctx.resourceManager;
    if (quality === Quality.Fast) {
      return job.monitor<ArrayBuffer>(Phase.Depth, () => spatial.estimate(p.bgra, p.w, p.h, resources), 5700);
    }
    const base = await job.monitor<ArrayBuffer>(Phase.Base, () => spatial.estimateBase(p.bgra, p.w, p.h, resources));
    return job.monitor<ArrayBuffer>(Phase.Repair, () => spatial.repair(p.bgra, p.w, p.h, base, resources), 8600);
  }

  private async result(path: string, depth: ArrayBuffer, job: ImportJob, spatial: SpatialEngine): Promise<void> {
    const imageMap = await openMap(path, 1240, 1160000);
    try {
      const p = await readPixels(imageMap);
      job.check();
      const still = await spatial.still(p.bgra, p.w, p.h, depth, 0.52, -0.16, 0.85, p.w, p.h, 0, 0);
      await job.present(still, true);
    } finally {
      await imageMap.release();
    }
    await job.linger(Phase.Reveal, 1250);
  }

  private async render(item: Pending, job: ImportJob, spatial: SpatialEngine): Promise<Photo> {
    const enhanced = item.factor > 1;
    const src = enhanced ? await this.enhance(item, job, spatial) : item.path;
    const photoPath = item.folder + '/photo.jpg';
    const map = await openMap(src, MAX_EDGE, MAX_AREA, !enhanced);
    let depth: ArrayBuffer;
    try {
      depth = await this.depth(map, item.quality, job, spatial);
      await job.gate();
      job.step(Phase.Writing);
      if (!validDepthSize(depth.byteLength)) throw new Error('DEPTH_SIZE');
      await writeBinary(item.folder + '/depth.bin', depth);
      if (!enhanced) await packJPEG(photoPath, map, 96);
    } finally {
      await map.release();
    }
    job.step(Phase.Thumbnail);
    const thumb = await openMap(photoPath, 560);
    try {
      await packJPEG(item.folder + '/thumb.jpg', thumb, 88);
    } finally {
      await thumb.release();
    }
    const file = await fs.open(photoPath, fs.OpenMode.READ_ONLY);
    let width = 0;
    let height = 0;
    try {
      const source = image.createImageSource(file.fd);
      try {
        const info = await source.getImageInfo();
        width = info.size.width;
        height = info.size.height;
      } finally {
        await source.release();
      }
    } finally {
      await fs.close(file);
    }
    const id = key() + '_' + width + 'x' + height + (enhanced ? '_x' + item.factor : '') +
      (item.quality === Quality.High ? '_q' : '');
    const photo = fromDirectory(this.library.root, id);
    if (!photo) throw new Error('IMAGE_SIZE');
    await job.gate();
    if (AppStorage.get<boolean>('foreground') !== false) {
      try {
        await this.result(photoPath, depth, job, spatial);
      } catch {
        // A low-memory teaser failure must not discard a fully processed photo.
        job.check();
      }
    }
    job.step(Phase.Commit);
    await fs.rename(item.folder, photo.folder);
    return photo;
  }

  async run(inputs: Source[], plan: ImportPlan, job: ImportJob, publish: (photo: Photo) => void): Promise<void> {
    try {
      const engine = await job.start();
      for (let i = 0; i < inputs.length; ++i) {
        await job.gate();
        job.step(Phase.Staging, i / inputs.length);
        try {
          await this.stage(inputs[i], plan.factorFor(inputs[i].eligible), plan.quality, job);
        } catch {
          job.check();
          this.errors++;
          this.reason = '无法暂存原图，请检查可用空间';
        }
      }
      const total = this.items.length;
      for (let i = 0; i < total; ++i) {
        await job.gate();
        const item = this.items[i];
        job.begin(i, total, item.factor);
        try {
          if (i > 0 || this.errors > 0) {
            await job.present(await openMap(item.path, 1480, 1460000, true), false);
          }
          const photo = await this.render(item, job, engine);
          ++this.published;
          publish(photo);
        } catch (error) {
          job.check();
          if ((error as Error).message === 'SR_CAPACITY') {
            ++this.oversized;
            this.reason = '该照片放大后超出设备处理能力，已跳过';
          } else {
            this.reason = failureMessage(job.phase);
          }
          ++this.errors;
          await fs.rmdir(item.folder).catch(() => {});
        }
      }
      job.check();
      if (this.published) job.step(Phase.Done);
    } finally {
      job.close();
      if (job.cancelled && !job.retain) await this.discard();
      else this.items = [];
    }
  }
}

function failureMessage(phase: Phase): string {
  if (phase === Phase.Reading) return '无法读取照片，请换一张重试';
  if (phase === Phase.Upscale || phase === Phase.Enhanced) return '超分未完成，可重试或跳过超分';
  if (phase === Phase.Base || phase === Phase.Repair) return '高精生成失败，可重试或选择快速';
  if (phase === Phase.Depth) return '景深生成失败，请重试';
  return '无法保存照片，请检查可用空间';
}
