import { image } from '@kit.ImageKit';
import { fileIo as fs, fileUri } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { Photo, MAX_AREA, DEPTH_BYTES, validDepthSize, scaledSize, exifCode, rotationDegrees, mirrored } from '../model/Photo';
import type { SpatialPlane } from 'libspatial.so';

export class Pixels {
  public bgra: ArrayBuffer;
  public w: number;
  public h: number;

  constructor(data: ArrayBuffer, w: number, h: number) {
    this.bgra = data;
    this.w = w;
    this.h = h;
  }
}

export function cover(photo: Photo, full: boolean = false): ResourceStr {
  if (!photo.sample) {
    return fileUri.getUriFromPath(photo.folder + (full ? '/photo.jpg' : '/thumb.jpg'));
  }
  switch (photo.id) {
    case 'ray': return full ? $rawfile('examples/ray.jpg') : $rawfile('examples/ray-thumb.jpg');
    case 'bay': return full ? $rawfile('examples/bay.jpg') : $rawfile('examples/bay-thumb.jpg');
    default: return full ? $rawfile('examples/city.jpg') : $rawfile('examples/city-thumb.jpg');
  }
}

async function decode(source: image.ImageSource, edge: number, area: number, orient: boolean,
  movie: boolean): Promise<image.PixelMap> {
  const size = (await source.getImageInfo()).size;
  const target = scaledSize(size.width, size.height, edge, area, movie);
  let code = 1;
  if (orient) {
    try {
      code = exifCode(await source.getImageProperty(image.PropertyKey.ORIENTATION, { defaultValue: 'Top-left' }));
    } catch {
      // Screenshots and many web images have no EXIF block.
    }
  }
  const map = await source.createPixelMap({
    desiredSize: target, desiredPixelFormat: image.PixelMapFormat.RGBA_8888,
    desiredDynamicRange: image.DecodingDynamicRange.SDR, editable: orient
  });
  try {
    if (mirrored(code)) await map.flip(true, false);
    const degrees = rotationDegrees(code);
    if (degrees !== 0) await map.rotate(degrees);
    return map;
  } catch (error) {
    await map.release();
    throw error as Error;
  }
}

export async function openMap(path: string, edge: number, area: number = MAX_AREA, orient: boolean = false,
  movie: boolean = false): Promise<image.PixelMap> {
  const file = await fs.open(path, fs.OpenMode.READ_ONLY);
  try {
    const source = image.createImageSource(file.fd);
    try {
      return await decode(source, edge, area, orient, movie);
    } finally {
      await source.release();
    }
  } finally {
    await fs.close(file);
  }
}

export async function readPixels(map: image.PixelMap, limit: number = MAX_AREA): Promise<Pixels> {
  const info = await map.getImageInfo();
  const w = info.size.width;
  const h = info.size.height;
  if (info.pixelFormat !== image.PixelMapFormat.RGBA_8888 || w * h > limit || w < 2 || h < 2) {
    throw new Error('IMAGE_FORMAT');
  }
  // The PositionArea overload always returns packed BGRA for non-YUV PixelMaps.
  // Set the stride explicitly for DMA-backed maps. The native worker converts it once.
  const data = new ArrayBuffer(w * h * 4);
  await map.readPixels({ pixels: data, offset: 0, stride: 4 * w, region: { size: info.size, x: 0, y: 0 } });
  return new Pixels(data, w, h);
}

export async function openPhoto(ctx: common.UIAbilityContext, uri: string, existing: Photo | undefined,
  edge: number, area: number = MAX_AREA, movie: boolean = false): Promise<image.PixelMap> {
  if (!existing) return openMap(uri, edge, area, true, movie);
  if (existing.sample) {
    const raw = await ctx.resourceManager.getRawFileContent('examples/' + existing.id + '.jpg');
    const source = image.createImageSource(raw.buffer as ArrayBuffer);
    try {
      return await decode(source, edge, area, false, movie);
    } finally {
      await source.release();
    }
  }
  return openMap(existing.folder + '/photo.jpg', edge, area, false, movie);
}

export async function pixelsOf(ctx: common.UIAbilityContext, photo: Photo, edge: number, area: number = MAX_AREA,
  movie: boolean = false): Promise<Pixels> {
  const map = await openPhoto(ctx, '', photo, edge, area, movie);
  try {
    return await readPixels(map);
  } finally {
    await map.release();
  }
}

export async function packJPEG(path: string, map: image.PixelMap, quality: number): Promise<void> {
  const file = await fs.open(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try {
    const packer = image.createImagePacker();
    try {
      await packer.packToFile(map, file.fd, { format: 'image/jpeg', quality: quality });
    } finally {
      await packer.release();
    }
    if ((await fs.stat(file.fd)).size <= 0) throw new Error('EMPTY_JPEG');
  } finally {
    await fs.close(file);
  }
}

export async function readDepth(ctx: common.UIAbilityContext, photo: Photo): Promise<ArrayBuffer> {
  if (photo.sample) {
    const raw = await ctx.resourceManager.getRawFileContent('examples/' + photo.id + '.depth');
    if (raw.byteLength !== DEPTH_BYTES) throw new Error('DEPTH_SIZE');
    return raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength) as ArrayBuffer;
  }
  const file = await fs.open(photo.folder + '/depth.bin', fs.OpenMode.READ_ONLY);
  try {
    const size = (await fs.stat(file.fd)).size;
    if (!validDepthSize(size)) throw new Error('DEPTH_SIZE');
    const data = new ArrayBuffer(size);
    if (await fs.read(file.fd, data) !== size) throw new Error('DEPTH_READ');
    return data;
  } finally {
    await fs.close(file);
  }
}

export async function loadLayers(ctx: common.UIAbilityContext, photo: Photo): Promise<SpatialPlane[]> {
  const depth = await readDepth(ctx, photo);
  const pixels = await pixelsOf(ctx, photo, 1440, 1400000);
  const spatial = (await import('libspatial.so')).default;
  const result = await spatial.layers(pixels.bgra, pixels.w, pixels.h, depth, AppStorage.get<boolean>('extraDepth') ? 2 : 1);
  for (const plane of result) {
    plane.left /= pixels.w;
    plane.top /= pixels.h;
    plane.width /= pixels.w;
    plane.height /= pixels.h;
  }
  return result;
}

export function releaseLayers(planes: SpatialPlane[]): void {
  for (const plane of planes) {
    plane.map.release().catch(() => {});
  }
}
