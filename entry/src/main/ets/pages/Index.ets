import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Photo, PhotoAction } from '../model/Photo';
import { Quality } from '../model/ComposerMotion';
import { display } from '@kit.ArkUI';
import { PhotoLibrary } from '../services/PhotoLibrary';
import { Source, selectPhotos, inspect } from '../services/Sources';
import { Phase, ImportPlan } from '../model/ImportPlan';
import { FrameSink, ImportJob, ImportMetrics } from '../services/ImportJob';
import { ImportQueue } from '../services/ImportQueue';
import { classify } from '../services/Style';
import { openPhoto } from '../services/Images';
import { PhotoMenu } from '../components/PhotoMenu';
import { PhotoWall } from '../components/PhotoWall';
import { Processing } from '../components/Processing';
import { ToolBack, Toolbox } from '../components/Toolbox';
import { Settings } from '../components/Settings';
import { About } from '../components/About';
import { Preview, PreviewBack } from '../components/Preview';
import { spring, ease } from '../components/Actions';

enum Page { Wall, Processing, Preview, Tools, Settings, About }

@Entry
@Component
struct Index {
  @StorageProp('reduceMotion') reduced: boolean = false;
  @State private page: Page = Page.Wall;
  @State private ready: boolean = false;
  @State private failed: boolean = false;
  @State private photos: Photo[] = [];
  @State private compact: boolean = false;
  @State private picking: boolean = false;
  @State private incoming: string = '';
  @State private phase: Phase = Phase.Choose;
  @State private progress: number = 0;
  @State private index: number = 1;
  @State private count: number = 1;
  @State private factor: number = 1;
  @State private resolution: string = '';
  @State private estimated: boolean = false;
  @State private quality: Quality = Quality.None;
  @State private eligible: number = 0;
  @State private queued: number = 0;
  private pending?: ImportQueue;
  private inputs: Source[] = [];
  private plan: ImportPlan = new ImportPlan(0, 0);
  private frames: FrameSink = new FrameSink();
  @State private scanning: boolean = false;
  @State private styleMessage: string = '';
  private scanVersion: number = 0;
  private resuming: boolean = false;
  private badInputs: number = 0;
  private original?: Photo;
  @State private fresh: string = '';
  private library?: PhotoLibrary;
  private job?: ImportJob;
  private selected?: Photo;
  @State private menuPhoto?: Photo = undefined;
  private action: PhotoAction = PhotoAction.Open;
  private wallProcess: boolean = false;
  private readonly toolBack: ToolBack = new ToolBack();
  private readonly previewBack: PreviewBack = new PreviewBack();
  private live: boolean = false;
  private freshTimer: number = -1;

  aboutToAppear(): void {
    this.live = true;
    this.reload();
  }

  aboutToDisappear(): void {
    this.live = false;
    clearTimeout(this.freshTimer);
    this.job?.abort(true);
  }

  onBackPress(): boolean {
    if (this.menuPhoto) {
      this.hideMenu();
      return true;
    }
    if (this.page === Page.Wall) return false;
    if (this.page === Page.Processing) this.cancel();
    else if (this.page === Page.Tools) this.toolBack.handle();
    else if (this.page === Page.About) this.route(Page.Settings);
    else if (this.page !== Page.Preview || !this.previewBack.handle()) this.route(Page.Wall);
    return true;
  }

  private route(page: Page): void {
    this.getUIContext().animateTo(page === Page.Wall ? spring(this.reduced, 0.43, 0.72) : ease(this.reduced), () => {
      this.page = page;
    });
  }

  private message(text: string): void {
    if (this.live) this.getUIContext().getPromptAction().showToast({ message: text });
  }

  private async reload(): Promise<void> {
    this.ready = false;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.library = new PhotoLibrary(ctx);
      this.compact = this.library.compact;
      this.photos = await this.library.list();
      this.pending = new ImportQueue(this.library);
      await this.pending.recover();
      this.queued = this.pending.count;
      this.failed = false;
    } catch {
      this.failed = true;
    } finally {
      this.ready = true;
    }
  }

  private async restore(): Promise<void> {
    if (!this.library) return;
    try {
      await this.library.restoreSamples();
      this.photos = await this.library.list();
      this.route(Page.Wall);
      this.message('已恢复示例照片');
    } catch {
      this.message('无法恢复示例照片');
    }
  }

  private changeDensity(): void {
    this.getUIContext().animateTo(spring(this.reduced, 0.47, 0.68), () => {
      this.compact = !this.compact;
    });
    this.library?.setCompact(this.compact).catch(() => this.message('未能记住排列方式'));
  }

  private cancel(): void {
    if (this.page !== Page.Processing) return;
    if (this.phase === Phase.Done) {
      this.complete();
      return;
    }
    if (!this.job && !this.resuming && this.plan.back()) {
      ++this.scanVersion;
      this.scanning = false;
      this.styleMessage = '';
      this.index = 1;
      this.progress = 0;
      this.displayInput(0, this.scanVersion);
      this.phase = this.plan.phase;
      return;
    }
    const batch = this.count > 1;
    this.job?.abort();
    this.job = undefined;
    this.inputs = [];
    this.route(this.original && !this.wallProcess ? Page.Preview : Page.Wall);
    if (batch && this.phase >= Phase.Staging) this.message('已停止处理，已完成的照片已保留');
  }

  private compose(inputs: Source[], photo?: Photo, resume: boolean = false): void {
    if (this.job || !this.live || !inputs.length) return;
    ++this.scanVersion;
    this.styleMessage = '';
    this.scanning = false;
    this.frames = new FrameSink();
    this.resuming = resume;
    this.count = resume && this.pending ? this.pending.count : inputs.length;
    this.index = 1;
    this.factor = 1;
    this.resolution = '';
    this.estimated = false;
    this.quality = resume && this.pending ? this.pending.quality : Quality.None;
    this.eligible = inputs.filter((item: Source) => item.eligible).length;
    this.plan = new ImportPlan(this.count, this.eligible);
    this.plan.quality = this.quality;
    this.progress = 0;
    this.original = photo;
    this.inputs = inputs;
    this.incoming = inputs[0].uri;
    this.phase = resume ? Phase.Staging : Phase.Choose;
    this.route(Page.Processing);
  }

  private async add(batch: boolean, existing?: Photo, fromWall: boolean = false): Promise<void> {
    const origin = existing && !fromWall ? Page.Preview : Page.Wall;
    if (!this.library || this.picking || this.job || this.page !== origin) return;
    this.wallProcess = fromWall;
    this.picking = true;
    this.badInputs = 0;
    try {
      const uris = existing ? [''] : await selectPhotos(batch);
      if (!uris.length || !this.live) return;
      const screenWidth = display.getDefaultDisplaySync().width;
      const inputs: Source[] = [];
      for (const uri of uris) {
        try {
          const source = await inspect(uri, screenWidth, existing);
          inputs.push(source);
        } catch {
          ++this.badInputs;
        }
      }
      if (!inputs.length) this.message('无法读取照片，请换一张重试');
      else if (this.page === origin) this.compose(inputs, existing);
    } catch (error) {
      if ((error as BusinessError).code !== 13900042) this.message('无法打开系统照片选择器，请重试');
    } finally {
      this.picking = false;
    }
  }

  private async resumePending(): Promise<void> {
    if (!this.pending || !this.queued || this.picking || this.job) return;
    this.picking = true;
    this.badInputs = 0;
    try {
      const first = await inspect(this.pending.first, display.getDefaultDisplaySync().width);
      this.compose([first], undefined, true);
    } catch {
      this.message('未完成的照片已损坏，可移除待处理任务');
    } finally {
      this.picking = false;
    }
  }

  private async discardPending(): Promise<void> {
    if (!this.pending || this.picking || this.job) return;
    this.picking = true;
    try {
      const result = await this.getUIContext().getPromptAction().showDialog({
        title: '放弃待处理的照片？', message: '图库原图和已完成的照片都会保留。',
        buttons: [{ text: '返回', color: $r('app.color.primary') }, { text: '放弃处理', color: $r('app.color.danger') }]
      });
      if (result.index === 1) {
        await this.pending.discard();
        this.queued = 0;
      }
    } catch {
      // Dismissing the dialog leaves the local copies available for recovery.
    } finally {
      this.picking = false;
    }
  }

  private choose(side: Quality): void {
    if (this.job || this.scanning || this.page !== Page.Processing || this.phase >= Phase.Staging) return;
    const next = this.plan.choose(side);
    if (next === Phase.Style && AppStorage.get<boolean>('autoStyle') !== false) {
      this.scanStyles();
      return;
    }
    this.phase = next;
    this.quality = this.plan.quality;
    if (this.phase === Phase.Staging) this.process();
  }

  private async displayInput(index: number, version: number): Promise<void> {
    const source = this.inputs[index];
    if (!this.library || !source || !this.frames.display) return;
    const frames = this.frames;
    try {
      const map = await openPhoto(this.library.ctx, source.uri, source.sample, 1480, 1460000);
      try {
        const size = (await map.getImageInfo()).size;
        if (this.live && this.scanVersion === version && frames.display && !this.job) {
          frames.display(map, size.width / size.height, false);
          return;
        }
      } catch {}
      await map.release();
    } catch {}
  }

  private async scanStyles(): Promise<void> {
    if (!this.library) return;
    const version = ++this.scanVersion;
    const plan = this.plan;
    this.scanning = true;
    this.phase = Phase.Staging;
    let done = 0;
    for (let i = 0; i < this.inputs.length; ++i) {
      const source = this.inputs[i];
      if (!source.eligible) continue;
      this.index = i + 1;
      const score = await classify(this.library.ctx, source);
      if (!this.live || version !== this.scanVersion || this.page !== Page.Processing) return;
      plan.record(i, score);
      this.progress = 100 * ++done / this.eligible;
    }
    const phase = plan.finishScan();
    const pending = plan.undecided.length;
    if (pending && plan.undecided[0] !== 0) await this.displayInput(plan.undecided[0], version);
    if (!this.live || version !== this.scanVersion || this.page !== Page.Processing) return;
    this.scanning = false;
    this.phase = phase;
    this.progress = 0;
    this.index = 1;
    if (pending) {
      this.styleMessage = this.count === 1 ? plan.feedback(0) : pending + ' 张未确定风格，统一手选一次';
      if (plan.anime + plan.real > 0) this.message('自动识别到二次元 ' + plan.anime + ' 张，非二次元 ' + plan.real + ' 张');
    } else {
      this.message(this.count === 1 ? plan.feedback(0) : '二次元 ' + plan.anime + ' 张 · 非二次元 ' + plan.real + ' 张');
      this.process();
    }
  }

  private update(metrics: ImportMetrics): void {
    this.styleMessage = metrics.style;
    this.index = metrics.index;
    this.count = metrics.count;
    this.factor = metrics.factor;
    this.estimated = metrics.estimate;
    this.progress = metrics.percent;
    this.resolution = metrics.resolution;
    this.phase = metrics.phase;
  }

  private async process(): Promise<void> {
    if (!this.library || this.job || !this.live || this.page !== Page.Processing || this.phase !== Phase.Staging) return;
    ++this.scanVersion;
    this.styleMessage = '';
    const job = new ImportJob(this.count, this.frames, (metrics: ImportMetrics) => {
      if (this.live && this.job === job) this.update(metrics);
    });
    this.job = job;
    const queue = this.resuming && this.pending ? this.pending : new ImportQueue(this.library);
    if (this.resuming) {
      this.pending = undefined;
      this.queued = 0;
    }
    try {
      await queue.run(this.resuming ? [] : this.inputs, this.plan, job, (photo: Photo) => {
        if (!this.live) return;
        this.fresh = photo.id;
        this.photos = [photo].concat(this.photos);
        clearTimeout(this.freshTimer);
        this.freshTimer = setTimeout(() => this.fresh = '', 1200);
      });
      if (!this.live || this.job !== job) return;
      if (queue.succeeded === 0) {
        this.message(queue.failure || '未能生成空间照片，请重试');
        this.route(this.original && !this.wallProcess ? Page.Preview : Page.Wall);
      } else if (queue.failures + this.badInputs > 0) {
        const extra = queue.overLimit ? '，其中 ' + queue.overLimit + ' 张超出设备能力' : '';
        this.message('完成 ' + queue.succeeded + ' 张，跳过 ' + (queue.failures + this.badInputs) + ' 张' + extra);
      }
    } catch {
      if (!this.live || this.job !== job || job.cancelled) return;
      this.message('处理被中断，已完成的照片已保留');
      this.route(this.original && !this.wallProcess ? Page.Preview : Page.Wall);
    } finally {
      if (this.job === job) {
        this.inputs = [];
        this.job = undefined;
      }
    }
  }

  private complete(): void {
    if (!this.live || this.page !== Page.Processing || this.phase !== Phase.Done) return;
    this.page = Page.Wall;
    this.original = undefined;
    this.incoming = '';
    this.phase = Phase.Choose;
  }

  private hideMenu(action?: PhotoAction): void {
    const photo = this.menuPhoto;
    if (!photo) return;
    this.getUIContext().animateTo(ease(this.reduced), () => {
      this.menuPhoto = undefined;
    });
    if (action !== undefined) this.open(photo, action);
  }

  private async open(photo: Photo, action: PhotoAction): Promise<void> {
    if (this.picking || this.page !== Page.Wall || !this.library) return;
    if (this.menuPhoto) return;
    if (action === PhotoAction.Menu) {
      this.getUIContext().animateTo(spring(this.reduced, 0.49, 0.72), () => {
        this.menuPhoto = photo;
      });
      return;
    }
    if (action === PhotoAction.Process) {
      await this.add(false, photo, true);
      return;
    }
    if (action === PhotoAction.Remove) {
      const label = photo.sample ? '隐藏示例' : '移出照片墙';
      try {
        const result = await this.getUIContext().getPromptAction().showDialog({
          title: label + '？',
          message: photo.sample ? '可在「设置」的「关于空间照片」中恢复。' : '删除应用内的副本和景深数据，保留图库原图。',
          buttons: [{ text: '取消', color: $r('app.color.ink') }, { text: label, color: $r('app.color.danger') }]
        });
        if (result.index === 1) await this.remove(photo);
      } catch {}
      return;
    }
    this.action = action;
    this.selected = photo;
    this.route(Page.Preview);
  }

  private async remove(photo: Photo): Promise<void> {
    if (!this.library) return;
    try {
      await this.library.remove(photo);
      this.photos = this.photos.filter((item: Photo) => item.id !== photo.id);
      this.route(Page.Wall);
      this.message(photo.sample ? '已隐藏示例照片' : '已移出照片墙');
    } catch {
      this.message('移除失败，请重试');
    }
  }

  build() {
    Stack() {
      // Only the backing surface crosses the system bars. Header and controls
      // keep ArkUI's safe insets even on cutout and gesture-navigation devices.
      Column().width('100%').height('100%').backgroundColor($r('app.color.canvas'))
        .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
        .hitTestBehavior(HitTestMode.None)
      PhotoWall({
        photos: this.photos, compact: this.compact, ready: this.ready, failed: this.failed,
        picking: this.picking, fresh: this.fresh,
        queued: this.queued, resume: () => this.resumePending(), discard: () => this.discardPending(),
        add: (batch: boolean) => this.add(batch), density: () => this.changeDensity(), retry: () => this.reload(),
        tools: () => this.route(Page.Tools),
        settings: () => this.route(Page.Settings), open: (photo: Photo, action: PhotoAction) => this.open(photo, action)
      })
        .scale({ x: this.page === Page.Wall || this.phase === Phase.Done || this.reduced ? 1 : 0.955, y: this.page === Page.Wall || this.phase === Phase.Done || this.reduced ? 1 : 0.955 })
        .opacity(this.page === Page.Wall || this.phase === Phase.Done ? 1 : 0.24)
        .enabled(this.page === Page.Wall && !this.picking && !this.menuPhoto)
        .accessibilityLevel(this.page === Page.Wall && !this.menuPhoto ? 'auto' : 'no-hide-descendants')
      if (this.menuPhoto) {
        PhotoMenu({ photo: this.menuPhoto, close: () => this.hideMenu(),
          select: (action: PhotoAction) => this.hideMenu(action) })
      }
      if (this.page === Page.Processing) {
        Processing({ uri: this.incoming, source: this.original?.sample ? this.original : undefined, reprocess: !!this.original,
          scanning: this.scanning, styleMessage: this.styleMessage,
          phase: this.phase, progress: this.progress, estimated: this.estimated, compact: this.compact, eligible: this.eligible,
          quality: this.quality, index: this.index, count: this.count, factor: this.factor, resolution: this.resolution,
          frames: this.frames, resume: () => this.process(), cancel: () => this.cancel(),
          choose: (mode: Quality) => this.choose(mode), leave: () => this.complete() })
      } else if (this.page === Page.Preview && this.selected && this.library) {
        Preview({ photo: this.selected, initial: this.action, back: this.previewBack, power: this.library.power(this.selected),
          close: () => this.route(Page.Wall), remove: (photo: Photo) => this.remove(photo),
          reprocess: (photo: Photo) => this.add(false, photo),
          savePower: (photo: Photo, value: number) => {
            this.library?.setPower(photo, value).catch(() => this.message('未能记住视差强度'));
          }
        })
      } else if (this.page === Page.Tools) {
        Toolbox({ back: this.toolBack, close: () => this.route(Page.Wall) })
      } else if (this.page === Page.Settings) {
        Settings({ close: () => this.route(Page.Wall), about: () => this.route(Page.About),
          change: (key: string, value: boolean | number) => {
            this.library?.option(key, value).catch(() => this.message('未能保存设置'));
          }
        })
      } else if (this.page === Page.About) {
        About({ close: () => this.route(Page.Settings), restore: () => this.restore() })
      }
    }
    .width('100%').height('100%')
    .backgroundColor($r('app.color.canvas'))
    .expandSafeArea([SafeAreaType.KEYBOARD], [SafeAreaEdge.BOTTOM])
  }
}
