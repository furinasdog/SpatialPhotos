import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { Photo, MAX_EDGE, needsEnhancement, scaledSize } from '../model/Photo';

export class Source {
  public uri: string;
  public width: number;
  public height: number;
  public extension: string;
  public eligible: boolean;
  public sample?: Photo;

  constructor(uri: string, width: number, height: number, extension: string,
    eligible: boolean, sample?: Photo) {
    this.uri = uri;
    this.width = width;
    this.height = height;
    this.extension = extension;
    this.eligible = eligible;
    this.sample = sample;
  }
}

export async function selectPhotos(batch: boolean): Promise<string[]> {
  const options = new photoAccessHelper.PhotoSelectOptions();
  options.MIMEType = photoAccessHelper.PhotoViewMIMETypes.IMAGE_TYPE;
  options.maxSelectNumber = batch ? 50 : 1;
  options.isOriginalSupported = true;
  return (await new photoAccessHelper.PhotoViewPicker().select(options)).photoUris;
}

function extension(mime: string): string {
  switch (mime.toLowerCase()) {
    case 'image/jpeg':
    case 'image/jpg': return 'jpg';
    case 'image/png': return 'png';
    case 'image/bmp': return 'bmp';
    case 'image/gif': return 'gif';
    case 'image/webp': return 'webp';
    case 'image/heic': return 'heic';
    case 'image/heif': return 'heif';
    case 'image/avif': return 'avif';
    case 'image/tiff': return 'tif';
    case 'image/x-adobe-dng': return 'dng';
    default: return 'img';
  }
}

export function isOriginal(name: string): boolean {
  return /^original\.(jpg|png|gif|bmp|webp|heic|heif|avif|tif|dng|img)$/.test(name);
}

export async function originalName(folder: string): Promise<string> {
  const found = (await fs.listFile(folder)).find((name: string) => isOriginal(name));
  return found === undefined ? 'photo.jpg' : found;
}

export async function inspect(uri: string, screenWidth: number, photo?: Photo): Promise<Source> {
  const always = AppStorage.get<boolean>('alwaysAsk') === true;
  if (photo?.sample) {
    return new Source('', photo.width, photo.height, 'jpg',
      needsEnhancement(photo.width, photo.height, screenWidth, always), photo);
  }
  const path = photo ? photo.folder + '/' + await originalName(photo.folder) : uri;
  const file = await fs.open(path, fs.OpenMode.READ_ONLY);
  try {
    const src = image.createImageSource(file.fd);
    try {
      const info = await src.getImageInfo();
      const w = info.size.width;
      const h = info.size.height;
      scaledSize(w, h, MAX_EDGE);
      return new Source(path, w, h, extension(info.mimeType || ''), needsEnhancement(w, h, screenWidth, always));
    } finally {
      await src.release();
    }
  } finally {
    await fs.close(file);
  }
}

export async function writeBinary(path: string, data: ArrayBuffer): Promise<void> {
  const file = await fs.open(path, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
  try {
    if (await fs.write(file.fd, data) !== data.byteLength) throw new Error('WRITE_FAILED');
  } finally {
    await fs.close(file);
  }
}

export async function preserve(ctx: common.UIAbilityContext, input: Source, folder: string): Promise<string> {
  const target = folder + '/original.' + input.extension;
  if (input.sample) {
    const raw = await ctx.resourceManager.getRawFileContent('examples/' + input.sample.id + '.jpg');
    await writeBinary(target, raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength) as ArrayBuffer);
  } else {
    const src = await fs.open(input.uri, fs.OpenMode.READ_ONLY);
    try {
      await fs.copyFile(src.fd, target);
    } finally {
      await fs.close(src);
    }
  }
  if ((await fs.stat(target)).size < 1) throw new Error('EMPTY_SOURCE');
  return target;
}
