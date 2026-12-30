import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { Photo, samples, fromDirectory, clamp, DEFAULT_POWER } from '../model/Photo';
export class PhotoLibrary {
  readonly root: string;
  private prefs: preferences.Preferences;

  readonly ctx: common.UIAbilityContext;

  constructor(ctx: common.UIAbilityContext) {
    this.ctx = ctx;
    this.root = ctx.filesDir + '/spatial-v1';
    this.prefs = preferences.getPreferencesSync(ctx, { name: 'spatial-v1' });
    AppStorage.setOrCreate('alwaysAsk', this.prefs.getSync('alwaysAsk', false) === true);
    AppStorage.setOrCreate('autoStyle', this.prefs.getSync('autoStyle', true) !== false);
    AppStorage.setOrCreate('limitSize', this.prefs.getSync('limitSize', true) !== false);
    AppStorage.setOrCreate('dots', this.prefs.getSync('dots', false) === true);
    AppStorage.setOrCreate('extraDepth', this.prefs.getSync('extraDepth', false) === true);
    const animations = this.prefs.getSync('animations', true) !== false;
    AppStorage.setOrCreate('animations', animations);
    AppStorage.setOrCreate('reduceMotion', !animations || AppStorage.get<boolean>('systemReduced') === true);
    const mode = this.prefs.getSync('backend', 0);
    AppStorage.setOrCreate('backend', typeof mode === 'number' && [0, 1, 2, 3].includes(mode) ? mode : 0);
  }

  async list(): Promise<Photo[]> {
    if (!(await fs.access(this.root))) await fs.mkdir(this.root, true);
    const names = await fs.listFile(this.root);
    const photos: Photo[] = [];
    for (const name of names) {
      const photo = fromDirectory(this.root, name);
      if (photo) {
        photos.push(photo);
      } else if (/^\.pending_[0-9]{13}_[0-9]{6}$/.test(name)) {
        // Only stale, app-owned transactions are eligible for cleanup after an interrupted launch.
        const stamp = Number(name.split('_')[1]);
        if (Date.now() - stamp > 3600000) await fs.rmdir(this.root + '/' + name).catch(() => {});
      }
    }
    photos.sort((a: Photo, b: Photo) => b.created - a.created);
    for (const sample of samples()) {
      if (!this.prefs.getSync('hidden.' + sample.id, false)) photos.push(sample);
    }
    return photos;
  }

  get compact(): boolean {
    return this.prefs.getSync('compact', false) === true;
  }

  power(photo: Photo): number {
    const stored = this.prefs.getSync('power.' + photo.id, DEFAULT_POWER);
    return typeof stored === 'number' ? clamp(stored, 0, AppStorage.get<boolean>('extraDepth') ? 200 : 100) : DEFAULT_POWER;
  }

  async option(name: string, value: boolean | number): Promise<void> {
    if (name === 'backend') {
      if (typeof value !== 'number' || ![0, 1, 2, 3].includes(value)) return;
    } else if (typeof value !== 'boolean' || !['autoStyle', 'alwaysAsk', 'limitSize', 'dots', 'extraDepth', 'animations'].includes(name)) return;
    if (name === 'animations') {
      AppStorage.setOrCreate('reduceMotion', !value || AppStorage.get<boolean>('systemReduced') === true);
    }
    AppStorage.setOrCreate(name, value);
    this.prefs.putSync(name, value);
    await this.prefs.flush();
  }

  async setCompact(value: boolean): Promise<void> {
    this.prefs.putSync('compact', value);
    await this.prefs.flush();
  }

  async setPower(photo: Photo, value: number): Promise<void> {
    this.prefs.putSync('power.' + photo.id, clamp(value, 0, AppStorage.get<boolean>('extraDepth') ? 200 : 100));
    await this.prefs.flush();
  }

  async restoreSamples(): Promise<void> {
    for (const sample of samples()) this.prefs.deleteSync('hidden.' + sample.id);
    await this.prefs.flush();
  }

  async remove(photo: Photo): Promise<void> {
    if (photo.sample) {
      this.prefs.putSync('hidden.' + photo.id, true);
    } else {
      const item = fromDirectory(this.root, photo.id);
      if (!item || item.folder !== photo.folder) throw new Error('UNKNOWN_PHOTO');
      await fs.rmdir(item.folder);
    }
    this.prefs.deleteSync('power.' + photo.id);
    await this.prefs.flush();
  }

}
