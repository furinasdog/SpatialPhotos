import { common, wantConstant, Want } from '@kit.AbilityKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { Photo, Size, MAX_EDGE, MAX_AREA, scaledSize } from '../model/Photo';
import { packJPEG, pixelsOf, readDepth } from './Images';
import { MovingBundle, copySource, makeFolder, saveDocument, share } from './Sharing';
import { createArchive } from './Archive';
import { SpatialManifest } from '../model/Archive';
import type { SpatialEngine } from 'libspatial.so';

export enum ExportType { Frame, Wallpaper, Video, Enhanced, Pair, Moving, ShareMoving, Archive, ShareArchive }

export class ViewPose {
  public x: number;
  public y: number;
  public power: number;

  constructor(x: number, y: number, power: number) {
    this.x = x;
    this.y = y;
    this.power = power;
  }
}

export class Framing {
  public aspect: number;
  public panX: number;
  public panY: number;

  constructor(aspect: number, panX: number = 0.5, panY: number = 0.5) {
    this.aspect = aspect;
    this.panX = panX;
    this.panY = panY;
  }
}

export enum ExportResult { Cancelled, Saved, Opened, OpenFailed, Shared, Ready, Document }

export async function saveToGallery(ctx: common.UIAbilityContext, path: string, movie: boolean = false): Promise<string> {
  const gallery = photoAccessHelper.getPhotoAccessHelper(ctx);
  const spec: photoAccessHelper.PhotoCreationConfig = {
    title: 'Spatial_' + Date.now(),
    fileNameExtension: movie ? 'mp4' : 'jpg',
    photoType: movie ? photoAccessHelper.PhotoType.VIDEO : photoAccessHelper.PhotoType.IMAGE
  };
  try {
    const targets = await gallery.showAssetsCreationDialog([fileUri.getUriFromPath(path)], [spec]);
    if (targets.length === 0 || !targets[0]) return '';
    if (!targets[0].startsWith('file://')) throw new Error('SAVE_URI');
    const target = await fs.open(targets[0], fs.OpenMode.WRITE_ONLY);
    try {
      const source = await fs.open(path, fs.OpenMode.READ_ONLY);
      try {
        await fs.copyFile(source.fd, target.fd);
      } finally {
        await fs.close(source);
      }
    } finally {
      await fs.close(target);
    }
    return targets[0];
  } finally {
    await gallery.release().catch(() => {});
  }
}

export class ExportJob {
  private engine?: SpatialEngine;
  private timer: number = -1;
  private stopped: boolean = false;
  saving: boolean = false;
  moving?: MovingBundle;

  private ctx: common.UIAbilityContext;
  private update: (value: number) => void;

  constructor(ctx: common.UIAbilityContext, update: (value: number) => void) {
    this.ctx = ctx;
    this.update = update;
  }

  cancel(): void {
    if (this.saving) return;
    this.stopped = true;
    this.engine?.cancelMovie();
  }

  private async video(path: string, photo: Photo, power: number, engine: SpatialEngine,
    limit: number): Promise<void> {
    const depth = await readDepth(this.ctx, photo);
    const pixels = await pixelsOf(this.ctx, photo, 1280, 1280 * 960, true);
    if (Math.min(pixels.w, pixels.h) < 64) throw new Error('VIDEO_SMALL');
    const file = await fs.open(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      if (this.stopped) throw new Error('CANCELLED');
      this.engine = engine;
      this.timer = setInterval(() => this.update(Math.floor(engine.movieProgress() * limit / 100)), 150);
      await engine.movie(pixels.bgra, pixels.w, pixels.h, depth, power, file.fd);
      if ((await fs.stat(file.fd)).size < 1024) throw new Error('VIDEO_EMPTY');
    } finally {
      this.engine = undefined;
      clearInterval(this.timer);
      await fs.close(file);
    }
  }

  private async frame(path: string, photo: Photo, pose: ViewPose, area: Framing | undefined,
    engine: SpatialEngine): Promise<void> {
    const depth = await readDepth(this.ctx, photo);
    const pixels = await pixelsOf(this.ctx, photo, MAX_EDGE);
    if (this.stopped) return;
    const size: Size = area ? scaledSize(Math.round(MAX_EDGE * area.aspect), MAX_EDGE, MAX_EDGE, MAX_AREA) :
      { width: pixels.w, height: pixels.h };
    const map = await engine.still(pixels.bgra, pixels.w, pixels.h, depth, pose.x, pose.y, pose.power,
      size.width, size.height, area?.panX ?? 0.5, area?.panY ?? 0.5);
    try {
      if (!this.stopped) await packJPEG(path, map, 97);
    } finally {
      await map.release();
    }
  }

  private progress(value: number): void {
    if (this.stopped) throw new Error('CANCELLED');
    this.update(value);
  }

  async run(kind: ExportType, photo: Photo, pose: ViewPose, area?: Framing,
    fill: boolean = true): Promise<ExportResult> {
    const archive = kind === ExportType.Archive || kind === ExportType.ShareArchive;
    const motion = kind === ExportType.ShareMoving || kind === ExportType.Moving;
    const movie = kind === ExportType.Video || kind === ExportType.Pair || archive || motion;
    const folder = await makeFolder(this.ctx);
    let retain = false;
    try {
      const native = (await import('libspatial.so')).default;
      this.progress(1);
      const path = folder + (movie ? '/preview.mp4' : '/frame.jpg');
      if (movie) {
        await this.video(path, photo, pose.power, native, archive ? 79 : 96);
        this.progress(archive ? 79 : 96);
      } else if (kind === ExportType.Enhanced) {
        await fs.copyFile(photo.folder + '/photo.jpg', path);
      } else {
        await this.frame(path, photo, pose, area, native);
      }
      if (this.stopped) return ExportResult.Cancelled;
      if (motion) {
        const still = await copySource(this.ctx, photo, folder, false);
        if (this.stopped) return ExportResult.Cancelled;
        const bundle = new MovingBundle(folder, still, path, kind === ExportType.ShareMoving);
        // Verify both local resources with Media Library Kit before offering a save grant.
        await photoAccessHelper.MediaAssetManager.loadMovingPhoto(this.ctx, bundle.image, bundle.video);
        if (this.stopped) return ExportResult.Cancelled;
        this.moving = bundle;
        retain = true;
        return ExportResult.Ready;
      }
      if (archive) {
        const meta = new SpatialManifest();
        meta.parallax = pose.power;
        meta.positionX = pose.x;
        meta.positionY = pose.y;
        meta.fit = fill ? 'cover' : 'contain';
        const out = await createArchive(this.ctx, photo, folder, native, meta, (n: number) => this.progress(n));
        this.saving = true;
        this.update(100);
        if (kind === ExportType.Archive) {
          return await saveDocument(this.ctx, out) ? ExportResult.Document : ExportResult.Cancelled;
        }
        await share(this.ctx, out);
        retain = true;
        return ExportResult.Shared;
      }
      if (kind === ExportType.Pair) {
        const source = await copySource(this.ctx, photo, folder, true);
        if (this.stopped) return ExportResult.Cancelled;
        this.saving = true;
        this.update(100);
        await share(this.ctx, source, path);
        retain = true;
        return ExportResult.Shared;
      }
      this.saving = true;
      this.update(100);
      const uri = await saveToGallery(this.ctx, path, movie);
      if (!uri) return ExportResult.Cancelled;
      if (kind !== ExportType.Wallpaper) return ExportResult.Saved;
      // Since API 9 only a system application may change wallpaper.
      const want: Want = {
        action: 'ohos.want.action.viewData', uri: uri, type: 'image/jpeg',
        flags: wantConstant.Flags.FLAG_AUTH_READ_URI_PERMISSION
      };
      try {
        await this.ctx.startAbility(want);
        return ExportResult.Opened;
      } catch {
        return ExportResult.OpenFailed;
      }
    } catch (error) {
      if (this.stopped) return ExportResult.Cancelled;
      throw error as Error;
    } finally {
      if (!retain) await fs.rmdir(folder).catch(() => {});
    }
  }
}
