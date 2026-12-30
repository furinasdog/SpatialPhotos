import { common } from '@kit.AbilityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { display } from '@kit.ArkUI';
import type { SpatialPlane } from 'libspatial.so';
import { MovingBundle, share } from '../services/Sharing';
import { originalName } from '../services/Sources';
import { ConfirmMoving, ExportSheet } from './ExportSheet';
import { Photo, PhotoAction, DEFAULT_POWER } from '../model/Photo';
import { loadLayers, releaseLayers } from '../services/Images';
import { CameraFrames } from '../model/Motion';
import { MotionDriver } from '../services/MotionDriver';
import { ExportJob, ExportType, ExportResult, Framing, ViewPose } from '../services/Export';
import { PhotoStage } from './PhotoStage';
import { Action, Tone, reveal, spring } from './Actions';

export class PreviewBack {
  handle: () => boolean = () => false;
}

@Component
export struct Preview {
  @StorageProp('windowInsets') private insets: Padding = { top: 0, bottom: 0 };
  @Require @Prop photo: Photo;
  initial: PhotoAction = PhotoAction.Open;
  @State private sheet: PhotoAction = PhotoAction.Open;
  @State private readyToSave: boolean = false;
  @State private shareMoving: boolean = false;
  @State private originalAvailable: boolean = false;
  @State private operation: ExportType = ExportType.Frame;
  private moving?: MovingBundle;
  back: PreviewBack = new PreviewBack();
  close: () => void = () => {};
  remove: (photo: Photo) => void = () => {};
  reprocess: (photo: Photo) => void = () => {};
  savePower: (photo: Photo, value: number) => void = () => {};
  @StorageProp('reduceMotion') reduced: boolean = false;
  @StorageProp('systemReduced') @Watch('reductionChanged') systemReduced: boolean = false;
  @StorageProp('foreground') @Watch('listenIfNeeded') foreground: boolean = true;
  @StorageProp('extraDepth') extraDepth: boolean = false;
  @State power: number = 65;
  @State private layers: SpatialPlane[] = [];
  private readonly camera: CameraFrames = new CameraFrames();
  @State private loaded: boolean = false;
  @State private sensorOn: boolean = true;
  @State private original: boolean = false;
  @State private immersed: boolean = false;
  @State private busy: boolean = false;
  @State private progress: number = 0;
  @State private exportingVideo: boolean = false;
  @State private framing: boolean = false;
  @State private panX: number = 0.5;
  @State private panY: number = 0.5;
  @State private cropRatio: number = 0;
  @State private fill: boolean = true;
  @State private turns: number = 0;
  private live: boolean = false;
  private lastStrength: number = DEFAULT_POWER;
  private menuOpen: boolean = false;
  private job?: ExportJob;
  private readonly driver: MotionDriver = new MotionDriver(this.camera.move, () => {
    this.sensorOn = false;
    this.notify('未读到姿态数据，可以拖动照片查看');
  });

  aboutToAppear(): void {
    this.live = true;
    this.sheet = this.initial;
    this.originalAvailable = this.photo.sample;
    if (!this.photo.sample) {
      originalName(this.photo.folder).then((name: string) => {
        if (this.live) this.originalAvailable = name !== 'photo.jpg';
      }).catch(() => {});
    }
    if (this.power > 0) this.lastStrength = this.power;
    this.sensorOn = !this.systemReduced && this.power > 0;
    this.driver.reduced = this.systemReduced;
    this.back.handle = () => this.handleBack();
    this.load();
  }

  aboutToDisappear(): void {
    this.live = false;
    this.back.handle = () => false;
    this.driver.destroy();
    this.job?.cancel();
    this.moving?.clear();
    releaseLayers(this.layers);
  }

  private notify(message: string): void {
    if (this.live) this.getUIContext().getPromptAction().showToast({ message: message, duration: 2400 });
  }

  private async load(): Promise<void> {
    this.loaded = false;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const layers = await loadLayers(ctx, this.photo);
      if (!this.live) {
        releaseLayers(layers);
        return;
      }
      this.layers = layers;
    } catch {
      this.notify('空间预览加载失败，可重试或查看原图');
    } finally {
      if (this.live) {
        this.loaded = true;
        this.listenIfNeeded();
      }
    }
  }

  private reductionChanged(): void {
    this.driver.reduced = this.systemReduced;
    if (this.driver.reduced) {
      this.sensorOn = false;
      this.driver.center();
    }
    this.listenIfNeeded();
  }

  private listenIfNeeded(): void {
    if (this.live && this.foreground && this.sensorOn && !this.busy && !this.menuOpen &&
      !this.original && !this.framing && this.sheet === PhotoAction.Open && !this.readyToSave && this.layers.length > 0 && this.power > 0) {
      this.driver.listen();
    } else {
      this.driver.pause();
    }
  }

  private setSheet(next: PhotoAction): void {
    this.getUIContext().animateTo(spring(this.reduced, 0.4, 0.82), () => this.sheet = next);
    this.listenIfNeeded();
  }

  private cancelMoving(): void {
    this.moving?.clear();
    this.moving = undefined;
    this.readyToSave = false;
    this.listenIfNeeded();
  }

  private async confirmMoving(): Promise<void> {
    const bundle = this.moving;
    if (!bundle || this.busy) return;
    this.busy = true;
    this.readyToSave = false;
    this.moving = undefined;
    this.progress = 100;
    try {
      const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
      const uri = await bundle.commit(ctx);
      this.notify('已保存动态照片');
      if (bundle.sharing && this.live) {
        try {
          await share(ctx, uri);
        } catch {
          this.notify('动态照片已保存，可从图库分享');
        }
      }
    } catch {
      this.notify('动态照片未能保存，请检查可用空间和图库授权');
    } finally {
      await bundle.clear();
      if (this.live) {
        this.busy = false;
        this.listenIfNeeded();
      }
    }
  }

  private handleBack(): boolean {
    if (this.sheet !== PhotoAction.Open) {
      this.setSheet(PhotoAction.Open);
      return true;
    }
    if (this.readyToSave) {
      this.cancelMoving();
      return true;
    }
    if (this.busy) {
      this.job?.cancel();
      return true;
    }
    if (this.framing) {
      this.wallpaper(false);
      return true;
    }
    if (this.immersed) {
      this.toggleTools();
      return true;
    }
    return false;
  }

  private exit(): void {
    if (!this.handleBack()) this.close();
  }

  private toggleTools(): void {
    if (this.framing || this.busy) return;
    this.getUIContext().animateTo(spring(this.reduced, 0.48, 0.76), () => this.immersed = !this.immersed);
  }

  private toggleOriginal(): void {
    this.original = !this.original;
    this.listenIfNeeded();
    if (!this.original && this.sensorOn) this.driver.center();
  }

  private toggleSensor(): void {
    // Original is a temporary comparison layer. A tap on Sense must always
    // return to the live camera, even if the sensor was enabled before comparing.
    const enable = this.original || !this.sensorOn || this.power === 0;
    this.original = false;
    if (enable && this.power === 0) {
      this.power = this.lastStrength;
      this.savePower(this.photo, this.power);
    }
    this.sensorOn = enable;
    this.listenIfNeeded();
    this.driver.center();
  }

  private wallpaper(show: boolean): void {
    if (show) {
      let aspect = 9 / 19.5;
      try {
        const screen = display.getDefaultDisplaySync();
        aspect = Math.min(screen.width, screen.height) / Math.max(screen.width, screen.height);
      } catch {}
      this.cropRatio = aspect;
      this.panX = 0.5;
      this.panY = 0.5;
    }
    this.getUIContext().animateTo(spring(this.reduced, 0.5, 0.76), () => this.framing = show);
    this.listenIfNeeded();
  }

  private async exportPhoto(kind: ExportType): Promise<void> {
    if (this.job || !this.live) return;
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    const job = new ExportJob(ctx, (value: number) => {
      if (this.live) this.progress = value;
    });
    this.job = job;
    this.operation = kind;
    this.sheet = PhotoAction.Open;
    this.exportingVideo = kind !== ExportType.Frame && kind !== ExportType.Wallpaper && kind !== ExportType.Enhanced;
    this.busy = true;
    this.progress = 0;
    this.listenIfNeeded();
    const pose = new ViewPose(this.camera.x, this.camera.y, this.original ? 0 : this.power / 100);
    const frame = this.framing ? new Framing(this.cropRatio, this.panX, this.panY) : undefined;
    try {
      const result = await job.run(kind, this.photo, pose, frame, this.fill);
      if (!this.live) {
        await job.moving?.clear();
        return;
      }
      if (result === ExportResult.Ready && job.moving) {
        this.moving = job.moving;
        this.shareMoving = job.moving.sharing;
        this.readyToSave = true;
      }
      if (result === ExportResult.Document) this.notify('空间照片已保存到文件');
      if (result === ExportResult.Saved) this.notify('已保存到图库');
      if (result === ExportResult.OpenFailed) this.notify('图片已保存，请在图库中打开并设为壁纸');
      if (result === ExportResult.Opened || result === ExportResult.OpenFailed) this.wallpaper(false);
    } catch (error) {
      const failure = error as BusinessError;
      const reason = /^([A-Z_]+)$/.test(failure.message) ? failure.message : 'SYSTEM';
      hilog.error(0, 'SpatialExport', 'Export %{public}d step %{public}d failed %{public}s %{public}d',
        kind, this.progress, reason, failure.code || 0);
      this.notify(this.progress === 100 && (kind === ExportType.Pair || kind === ExportType.ShareArchive) ?
        '无法打开系统分享面板' : '导出失败，请检查设备支持和可用空间');
    } finally {
      this.job = undefined;
      if (this.live) {
        this.busy = false;
        this.listenIfNeeded();
      }
    }
  }

  private async menu(): Promise<void> {
    if (this.menuOpen || this.job) return;
    this.menuOpen = true;
    this.listenIfNeeded();
    const prompt = this.getUIContext().getPromptAction();
    const removeText = this.photo.sample ? '隐藏示例' : '移出照片墙';
    try {
      const selection = await prompt.showActionMenu({
        buttons: [
          { text: '保存当前画面', color: $r('app.color.ink') },
          { text: '重新处理', color: $r('app.color.ink') },
          { text: removeText, color: $r('app.color.danger') }
        ]
      });
      if (!this.live) return;
      if (selection.index === 0) {
        await this.exportPhoto(ExportType.Frame);
      } else if (selection.index === 1) {
        this.driver.pause();
        this.reprocess(this.photo);
      } else if (selection.index === 2) {
        const confirmed = await prompt.showDialog({
          title: removeText + '？',
          message: this.photo.sample ? '可在「关于空间照片」中恢复。' : '应用内的照片和景深数据将被删除。图库原图会保留。',
          buttons: [
            { text: '取消', color: $r('app.color.ink') },
            { text: removeText, color: $r('app.color.danger') }
          ]
        });
        if (this.live && confirmed.index === 1) this.remove(this.photo);
      }
    } catch {
      // The system menu rejects its promise when dismissed by a back gesture.
    } finally {
      this.menuOpen = false;
      if (this.live) this.listenIfNeeded();
    }
  }

  @Builder
  private header() {
    Row() {
      Action({ icon: $r('sys.symbol.chevron_backward'), hint: this.framing ? '返回预览' : '返回照片墙',
        action: () => this.exit() })
      Text(this.framing ? '壁纸取景' : this.photo.title)
        .layoutWeight(1).margin({ left: 6 }).fontSize(17).fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.ink')).maxLines(1)
      if (!this.framing) {
        Action({ label: this.fill ? '全图' : '铺满', hint: this.fill ? '显示完整照片' : '铺满预览区域',
          textOnly: true, span: 56, tone: Tone.Secondary, tall: 36,
          action: () => this.getUIContext().animateTo(spring(this.reduced, 0.46, 0.81), () => {
            this.fill = !this.fill;
          }) })
        Action({ icon: $r('sys.symbol.ellipsis_circle'), hint: '更多操作', action: () => this.menu() })
      }
    }
    .width('100%').padding({ left: 10, right: 10, top: 5, bottom: 5 })
    .transition(reveal(this.reduced, -24))
  }

  @Builder
  private tools() {
    Column({ space: 8 }) {
      Row({ space: 4 }) {
        Action({ label: '原图', icon: $r('sys.symbol.picture'), span: '100%',
          tone: this.original ? Tone.Selected : Tone.Plain,
          action: () => this.toggleOriginal() }).layoutWeight(1)
        Action({ label: '感应', icon: $r('sys.symbol.gyroscope'), span: '100%',
          tone: this.sensorOn && !this.original && this.power > 0 ? Tone.Selected : Tone.Plain,
          hint: this.original ? '感应，返回空间预览' : '感应',
          angle: this.sensorOn && !this.original && this.power > 0 ? 0 : -24, action: () => this.toggleSensor() }).layoutWeight(1)
        Action({ label: '回正', icon: $r('sys.symbol.scope'), span: '100%', angle: 90 * this.turns,
          blocked: this.original, action: () => {
            this.turns++;
            this.driver.center();
          } }).layoutWeight(1)
      }.width('100%')
      Row() {
        Text('视差').fontSize(14).fontColor($r('app.color.muted'))
        Slider({ min: 0, max: this.extraDepth ? 200 : 100, step: 1, value: this.power, style: SliderStyle.InSet })
          .layoutWeight(1).height(42).blockColor($r('app.color.primary'))
          .selectedColor($r('app.color.primary')).trackColor($r('app.color.surface'))
          .enabled(!this.original).accessibilityText('视差强度')
          .onChange((value: number, mode: SliderChangeMode) => {
            const changed = (this.power === 0) !== (value === 0);
            this.power = Math.round(value);
            if (this.power > 0) this.lastStrength = this.power;
            if (changed) this.listenIfNeeded();
            if (mode === SliderChangeMode.End || mode === SliderChangeMode.Click) this.savePower(this.photo, this.power);
          })
        Text(this.power + '%').fontSize(14).fontColor($r('app.color.muted')).width(53).textAlign(TextAlign.End)
      }
      .width('100%').padding({ left: 8, right: 8 }).opacity(this.original ? 0.45 : 1)
      Row({ space: 10 }) {
        Action({ label: '分享', icon: $r('sys.symbol.share'), tone: Tone.Secondary,
          tall: 50, span: '100%', action: () => this.setSheet(PhotoAction.Share) }).layoutWeight(1)
        Action({ label: '保存', icon: $r('sys.symbol.square_and_arrow_down'), tone: Tone.Secondary,
          tall: 50, span: '100%', action: () => this.setSheet(PhotoAction.Save) }).layoutWeight(1)
        Action({ label: '用作壁纸', icon: $r('sys.symbol.rectangle_stack'), tone: Tone.Primary,
          tall: 50, span: '100%', action: () => this.wallpaper(true) }).layoutWeight(1.32)
      }.width('100%')
    }
    .width('100%')
  }

  @Builder
  private controls() {
    Column({ space: 10 }) {
      if (this.framing) {
        Text('拖动调整取景。保存后，在图库的「更多」中将这张静态图片设为壁纸。')
          .fontSize(14).lineHeight(21).fontColor($r('app.color.muted'))
          .textAlign(TextAlign.Center).margin({ left: 8, right: 8 })
        Action({ label: '保存并打开图库', tone: Tone.Primary, textOnly: true, span: '100%', tall: 50,
          action: () => this.exportPhoto(ExportType.Wallpaper) })
      } else if (!this.loaded) {
        LoadingProgress().height(36).width(36).color($r('app.color.primary'))
      } else if (this.layers.length === 0) {
        Action({ label: '重试空间预览', textOnly: true, tone: Tone.Secondary, span: 160, action: () => this.load() })
      } else {
        this.tools()
      }
    }
    .width('100%').constraintSize({ maxWidth: 550, minHeight: this.framing ? 0 : 180 })
    .justifyContent(FlexAlign.Center)
    .padding({ left: 16, right: 16, bottom: 16, top: 12 })
    .transition(reveal(this.reduced, 28))
  }

  private progressText(): string {
    if (this.progress === 100) {
      if (this.operation === ExportType.Pair || this.operation === ExportType.ShareArchive) return '打开分享面板';
      if (this.operation === ExportType.Archive) return '选择保存位置';
      return '正在保存到图库';
    }
    if (this.operation === ExportType.Archive || this.operation === ExportType.ShareArchive) {
      return '打包空间照片 ' + this.progress + '%';
    }
    return this.exportingVideo ? '生成动态预览 ' + this.progress + '%' : '正在生成图片';
  }

  @Builder
  private saving() {
    Stack() {
      Column({ space: 16 }) {
        if (this.exportingVideo && this.progress < 100) {
          Progress({ value: this.progress, total: 100, type: ProgressType.Ring })
            .width(52).height(52).color($r('app.color.primary'))
        } else {
          LoadingProgress().width(44).height(44).color($r('app.color.primary'))
        }
        Text(this.progressText())
          .fontSize(17).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
        if (this.progress < 100) {
          Action({ label: '取消', textOnly: true, tone: Tone.Secondary, span: 110, action: () => this.job?.cancel() })
        }
      }
      .width('78%').constraintSize({ maxWidth: 320 }).padding(24).borderRadius(24)
      .backgroundColor($r('app.color.raised')).transition(reveal(this.reduced))
    }
    .width('100%').height('100%').backgroundColor($r('app.color.scrim'))
    .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .hitTestBehavior(HitTestMode.Default)
  }

  build() {
    Stack() {
      Column() {
        if (!this.immersed) {
          this.header()
        }
        Column() {
          PhotoStage({ photo: this.photo, driver: this.driver, layers: $layers, camera: this.camera,
            original: this.original, power: this.power, fill: this.fill,
            cropRatio: this.framing ? this.cropRatio : 0, panX: $panX, panY: $panY,
            tap: () => this.toggleTools() })
            .layoutWeight(1)
          if (!this.immersed) {
            this.controls()
          }
        }
        .width('100%').layoutWeight(1)
      }
      .width('100%').height('100%').padding(this.immersed ? 0 : this.insets).enabled(!this.busy && !this.readyToSave && this.sheet === PhotoAction.Open)
      .accessibilityLevel(this.busy || this.readyToSave || this.sheet !== PhotoAction.Open ? 'no-hide-descendants' : 'auto')
      if (this.sheet !== PhotoAction.Open) {
        ExportSheet({ sharing: this.sheet === PhotoAction.Share, enhanced: this.photo.multiplier > 1,
          disabled: this.original || this.power === 0, originalAvailable: this.originalAvailable,
          close: () => this.setSheet(PhotoAction.Open), select: (item: ExportType) => this.exportPhoto(item) })
      }
      if (this.readyToSave) {
        ConfirmMoving({ sharing: this.shareMoving, confirm: () => this.confirmMoving(), close: () => this.cancelMoving() })
      }
      if (this.busy) {
        this.saving()
      }
    }
    .width('100%').height('100%')
    .backgroundColor(this.immersed ? Color.Black : $r('app.color.canvas'))
    .expandSafeArea(this.immersed ? [SafeAreaType.SYSTEM, SafeAreaType.CUTOUT] : [SafeAreaType.KEYBOARD],
      [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    .transition(reveal(this.reduced, 36))
  }
}
