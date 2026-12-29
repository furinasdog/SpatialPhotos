import { common } from '@kit.AbilityKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { fileIo as fs, fileUri, picker } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { systemShare } from '@kit.ShareKit';
import { Photo } from '../model/Photo';
import { originalName, writeBinary } from './Sources';

// Only the system share sheet receives read access to the selected artifacts.
// Some targets read lazily, so keep published files alive past panel dismissal.
const PREFIX = 'spatial-share-';
const TTL = 24 * 60 * 60 * 1000;

export async function sweepCache(ctx: common.UIAbilityContext): Promise<void> {
  const names = await fs.listFile(ctx.cacheDir);
  for (const name of names) {
    if (!/^spatial-share-[0-9]{13}-[0-9]{6}$/.test(name)) continue;
    const stamp = Number(name.slice(PREFIX.length, PREFIX.length + 13));
    if (Date.now() - stamp > TTL) await fs.rmdir(ctx.cacheDir + '/' + name).catch(() => {});
  }
}

export async function makeFolder(ctx: common.UIAbilityContext): Promise<string> {
  const name = PREFIX + Date.now() + '-' + Math.floor(100000 + Math.random() * 900000);
  const folder = ctx.cacheDir + '/' + name;
  await fs.mkdir(folder);
  return folder;
}

export async function copySource(ctx: common.UIAbilityContext, photo: Photo, folder: string,
  original: boolean): Promise<string> {
  const name = photo.sample || !original ? 'photo.jpg' : await originalName(photo.folder);
  const out = folder + '/' + (original ? 'original' : 'photo') + name.slice(name.lastIndexOf('.'));
  if (photo.sample) {
    const raw = await ctx.resourceManager.getRawFileContent('examples/' + photo.id + '.jpg');
    await writeBinary(out, raw.buffer.slice(raw.byteOffset, raw.byteOffset + raw.byteLength) as ArrayBuffer);
  } else {
    await fs.copyFile(photo.folder + '/' + name, out);
  }
  return out;
}

function fileType(path: string): string {
  if (path.endsWith('.spatialphoto')) return uniformTypeDescriptor.UniformDataType.FILE;
  if (path.endsWith('.jpg')) return uniformTypeDescriptor.UniformDataType.JPEG;
  if (path.endsWith('.mp4')) return uniformTypeDescriptor.UniformDataType.MPEG4;
  try {
    const inferred = uniformTypeDescriptor.getUniformDataTypeByFilenameExtension(path.slice(path.lastIndexOf('.')));
    if (inferred) return inferred;
  } catch {}
  return uniformTypeDescriptor.UniformDataType.IMAGE;
}

export async function share(ctx: common.UIAbilityContext, path: string, movie: string = ''): Promise<void> {
  const asset = path.startsWith('file://');
  const data = new systemShare.SharedData({
    utd: asset ? uniformTypeDescriptor.UniformDataType.JPEG : fileType(path),
    uri: asset ? path : fileUri.getUriFromPath(path)
  });
  if (movie) {
    data.addRecord({ utd: uniformTypeDescriptor.UniformDataType.MPEG4, uri: fileUri.getUriFromPath(movie) });
  }
  const panel = new systemShare.ShareController(data);
  await panel.show(ctx, {
    selectionMode: movie ? systemShare.SelectionMode.BATCH : systemShare.SelectionMode.SINGLE,
    previewMode: systemShare.SharePreviewMode.DEFAULT
  });
}

export async function saveDocument(ctx: common.UIAbilityContext, path: string): Promise<boolean> {
  const options = new picker.DocumentSaveOptions();
  options.newFileNames = [path.slice(path.lastIndexOf('/') + 1)];
  const targets = await new picker.DocumentViewPicker(ctx).save(options);
  if (!targets.length || !targets[0]) return false;
  const src = await fs.open(path, fs.OpenMode.READ_ONLY);
  try {
    const dst = await fs.open(targets[0], fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      await fs.copyFile(src.fd, dst.fd);
    } finally {
      await fs.close(dst);
    }
  } finally {
    await fs.close(src);
  }
  return true;
}

export class MovingBundle {
  readonly folder: string;
  readonly image: string;
  readonly video: string;
  readonly sharing: boolean;

  constructor(folder: string, image: string, video: string, sharing: boolean) {
    this.folder = folder;
    this.image = fileUri.getUriFromPath(image);
    this.video = fileUri.getUriFromPath(video);
    this.sharing = sharing;
  }

  // This method is called directly by the system SaveButton success callback.
  // All slow work, including video encoding, is done before the temporary grant.
  async commit(ctx: common.UIAbilityContext): Promise<string> {
    const helper = photoAccessHelper.getPhotoAccessHelper(ctx);
    try {
      const record = photoAccessHelper.MediaAssetChangeRequest.createAssetRequest(ctx,
        photoAccessHelper.PhotoType.IMAGE, 'jpg', {
          title: 'Spatial_' + Date.now(), subtype: photoAccessHelper.PhotoSubtype.MOVING_PHOTO
        });
      record.addResource(photoAccessHelper.ResourceType.IMAGE_RESOURCE, this.image);
      record.addResource(photoAccessHelper.ResourceType.VIDEO_RESOURCE, this.video);
      await helper.applyChanges(record);
      return record.getAsset().uri;
    } finally {
      await helper.release().catch(() => {});
    }
  }

  async clear(): Promise<void> {
    await fs.rmdir(this.folder).catch(() => {});
  }
}
