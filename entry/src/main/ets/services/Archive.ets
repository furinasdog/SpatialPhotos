import { common } from '@kit.AbilityKit';
import { zlib } from '@kit.BasicServicesKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import type { SpatialEngine } from 'libspatial.so';
import { SpatialManifest } from '../model/Archive';
import { Photo, DEPTH_BYTES, MAX_EDGE, RESTORED_BYTES } from '../model/Photo';
import { packJPEG, pixelsOf, readDepth } from './Images';
import { copySource } from './Sharing';
import { originalName, writeBinary } from './Sources';

export async function createArchive(ctx: common.UIAbilityContext, photo: Photo, folder: string,
  spatial: SpatialEngine, manifest: SpatialManifest, progress: (n: number) => void): Promise<string> {
  const files = [folder + '/preview.mp4'];
  manifest.width = photo.width;
  manifest.height = photo.height;
  manifest.depthModel = photo.detailed ? 'DA3-Base' : 'DA2-Small';
  manifest.upscaleModel = photo.multiplier === 4 ? 'RealESRGAN-x4plus-anime-6B' :
    (photo.multiplier === 2 ? 'RealESRGAN-x2plus' : '');
  manifest.originalPreserved = photo.sample || await originalName(photo.folder) !== 'photo.jpg';
  const source = await copySource(ctx, photo, folder, true);
  manifest.original = source.slice(folder.length + 1);
  files.push(source);
  files.push(await copySource(ctx, photo, folder, false));
  progress(82);
  const depth = await readDepth(ctx, photo);
  const depthPath = folder + '/' + manifest.depth;
  await writeBinary(depthPath, depth.slice(0, DEPTH_BYTES));
  files.push(depthPath);
  if (depth.byteLength === RESTORED_BYTES) {
    manifest.repair = 'repair.bin';
    manifest.repairEncoding = 'SPR1-RGBA8';
    manifest.repairModel = 'LaMa-Dilated';
    const path = folder + '/' + manifest.repair;
    await writeBinary(path, depth.slice(DEPTH_BYTES));
    files.push(path);
  }
  progress(85);
  const p = await pixelsOf(ctx, photo, MAX_EDGE);
  manifest.backgroundWidth = p.w;
  manifest.backgroundHeight = p.h;
  const plate = await spatial.background(p.bgra, p.w, p.h, depth);
  try {
    const path = folder + '/' + manifest.background;
    await packJPEG(path, plate, 96);
    files.push(path);
  } finally {
    await plate.release();
  }
  progress(91);
  const meta = folder + '/manifest.json';
  const file = await fs.open(meta, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try {
    const json = JSON.stringify(manifest);
    if (await fs.write(file.fd, json) !== json.length) throw new Error('MANIFEST_WRITE');
  } finally {
    await fs.close(file);
  }
  files.push(meta);
  const zip = folder + '/payload.zip';
  // A regular ZIP, with simple file names and per-file CRCs. The compressed
  // photo and AVC streams do not benefit from another round of compression.
  await zlib.compressFiles(files, zip, { level: zlib.CompressLevel.COMPRESS_LEVEL_NO_COMPRESSION });
  if ((await fs.stat(zip)).size < DEPTH_BYTES) throw new Error('ARCHIVE_EMPTY');
  const output = folder + '/Spatial_' + Date.now() + '.spatialphoto';
  await fs.rename(zip, output);
  for (const path of files) await fs.unlink(path);
  progress(98);
  return output;
}
