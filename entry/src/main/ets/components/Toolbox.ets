import { common } from '@kit.AbilityKit';
import { displaySync } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { Brush } from '../model/Brush';
import { CardPose } from '../model/ComposerMotion';
import { samples, superSize } from '../model/Photo';
import { styleFactor, styleFeedback } from '../model/ImportPlan';
import { openMap, openPhoto } from '../services/Images';
import { Source, inspect, selectPhotos } from '../services/Sources';
import { saveToGallery } from '../services/Export';
import { classify } from '../services/Style';
import { ToolJob, ToolResult } from '../services/ToolJob';
import { BrushOverlay } from './BrushOverlay';
import { Action, Tone, reveal, spring } from './Actions';
import { GUTTER, PhotoSheet } from './PhotoSheet';

export class ToolBack {
  handle: () => void = () => {};
}

@Component
export struct Toolbox {
  @StorageProp('windowInsets') private insets: Padding = { top: 0, bottom: 0 };
  @StorageProp('reduceMotion') @Watch('animateSheet') reduced: boolean = false;
  @StorageProp('foreground') @Watch('animateSheet') visible: boolean = true;
  @StorageProp('dots') dots: boolean = false;
  @StorageProp('autoStyle') auto: boolean = true;
  @StorageProp('limitSize') limited: boolean = true;
  @Require back: ToolBack;
  close: () => void = () => {};

  @State private upscale: boolean = false;
  @State private aspect: number = 0;
  @State private availableW: number = 320;
  @State private availableH: number = 420;
  @State private diameter: number = 8;
  @State private strokes: number = 0;
  @State private revision: number = 0;
  @State private factor: number = 0;
  @State private feedback: string = '';
  @State private reading: boolean = false;
  @State private scanning: boolean = false;
  @State private busy: boolean = false;
  @State private saving: boolean = false;
  @State private saved: boolean = false;
  @State private progress: number = 0;
  @State private inputSize: string = '';
  @State private output: string = '';
  private readonly brush: Brush = new Brush();
  private readonly sheet: PhotoSheet = new PhotoSheet();
  private readonly pose: CardPose = new CardPose();
  private sync?: displaySync.DisplaySync;
  private lastFrame: number = 0;
  private revealLeft: number = 0;
  private source?: Source;
  private result?: ToolResult;
  private job?: ToolJob;
  private alive: boolean = false;
  private decided: boolean = false;
  private dialog: boolean = false;

  private context(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private toast(message: string): void {
    if (this.alive) this.getUIContext().getPromptAction().showToast({ message });
  }

  aboutToAppear(): void {
    this.alive = true;
    this.back.handle = () => this.goBack();
    this.pose.progress = 1;
    this.sheet.configure(this.getUIContext().vp2px(1), 0x28ffffff, 0, 0);
    try {
      this.sync = displaySync.create();
      this.sync.on('frame', this.paint);
      this.sync.setExpectedFrameRateRange({ min: 30, expected: 60, max: 60 });
    } catch {}
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.back.handle = () => {};
    this.job?.cancel();
    this.sync?.stop();
    this.sync?.off('frame', this.paint);
    this.sheet.dispose();
    if (!this.saving) this.result?.discard();
  }

  private readonly paint = (info: displaySync.IntervalInfo): void => {
    if (!this.alive) return;
    const elapsed = this.lastFrame ? Math.min(0.07, (info.timestamp - this.lastFrame) * 1e-9) : 1 / 60;
    this.lastFrame = info.timestamp;
    this.revealLeft -= elapsed;
    this.sheet.animate(this.pose, 6, this.reduced, this.busy, this.dots, elapsed);
    if (!this.busy && this.revealLeft <= 0) this.sync?.stop();
  };

  private animateSheet(): void {
    if (!this.alive) return;
    this.lastFrame = 0;
    this.sheet.animate(this.pose, 6, this.reduced || !this.sync, this.busy, this.dots, 0);
    if (this.visible && !this.reduced && (this.busy || this.revealLeft > 0)) this.sync?.start();
    else this.sync?.stop();
  }

  private async confirmDiscard(): Promise<boolean> {
    if (this.dialog) return false;
    if (this.result ? this.saved : !this.strokes) return true;
    this.dialog = true;
    try {
      const answer = await this.getUIContext().getPromptAction().showDialog({
        title: this.result ? '放弃未保存的结果？' : '放弃当前涂抹？',
        message: '图库中的原图会保留。',
        buttons: [{ text: '返回', color: $r('app.color.primary') }, { text: '放弃', color: $r('app.color.danger') }]
      });
      return this.alive && answer.index === 1;
    } catch {
      return false;
    } finally {
      this.dialog = false;
    }
  }

  private async goBack(): Promise<void> {
    if (this.busy) {
      this.stop();
      return;
    }
    if (this.saving || this.reading || !await this.confirmDiscard() || !this.alive) return;
    if (this.result) await this.edit();
    else this.close();
  }

  private async show(map: image.PixelMap, reveal: boolean, owner?: ToolJob): Promise<void> {
    let accepted = false;
    try {
      const size = (await map.getImageInfo()).size;
      if (!this.alive || (owner && this.job !== owner)) return;
      this.aspect = size.width / size.height;
      this.sheet.show(map, this.aspect, reveal && !!this.sync && !this.reduced);
      accepted = true;
      this.revealLeft = reveal ? 1.7 : 0;
      this.animateSheet();
    } finally {
      if (!accepted) await map.release();
    }
  }

  private async pick(example: number = -1): Promise<void> {
    if (this.busy || this.reading || this.result || !await this.confirmDiscard() || !this.alive) return;
    this.reading = true;
    try {
      const files = example < 0 ? await selectPhotos(false) : [''];
      if (!files.length || !this.alive) return;
      const src = await inspect(files[0], 0, example < 0 ? undefined : samples()[example]);
      if (!this.alive) return;
      await this.show(await openPhoto(this.context(), src.uri, src.sample, 1600, 1800000), false);
      if (!this.alive) return;
      this.source = src;
      this.factor = 0;
      this.feedback = '';
      this.decided = false;
      this.scanning = false;
      this.saved = false;
      this.clear(false);
      const rotated = (this.aspect > 1) !== (src.width > src.height);
      this.inputSize = rotated ? src.height + ' × ' + src.width : src.width + ' × ' + src.height;
      if (this.upscale) this.identify();
    } catch {
      this.toast('未能读取照片，请重新选择');
    } finally {
      this.reading = false;
    }
  }

  private async identify(): Promise<void> {
    const src = this.source;
    if (!src || !this.auto || this.decided || this.scanning) return;
    this.scanning = true;
    const score = await classify(this.context(), src);
    if (!this.alive || this.source !== src) return;
    this.scanning = false;
    this.decided = true;
    this.feedback = styleFeedback(score);
    this.factor = styleFactor(score);
  }

  private switchTool(upscale: boolean): void {
    if (this.busy || this.result || this.upscale === upscale) return;
    this.brush.end();
    this.getUIContext().animateTo(spring(this.reduced), () => this.upscale = upscale);
    if (upscale) this.identify();
  }

  private selectFactor(factor: number): void {
    if (this.scanning || this.busy) return;
    this.decided = true;
    this.factor = factor;
    this.feedback = factor === 4 ? '手动选择 · 二次元' : '手动选择 · 非二次元';
  }

  private clear(undo: boolean): void {
    if (undo) this.brush.undo();
    else this.brush.clear();
    this.strokes = this.brush.count;
    ++this.revision;
  }

  private stop(): void {
    this.job?.cancel();
    this.job = undefined;
    this.busy = false;
    this.animateSheet();
  }

  private async run(): Promise<void> {
    if (!this.source || this.busy || this.result || this.reading ||
      (this.upscale ? !this.factor || this.scanning : !this.strokes)) return;
    const job = new ToolJob();
    this.job = job;
    this.busy = true;
    this.progress = 0;
    this.animateSheet();
    let output: ToolResult | undefined = undefined;
    try {
      output = await job.run(this.context(), this.source, this.upscale ? this.factor : 1, this.brush.buffer(),
        (progress: number) => {
          if (this.alive && this.job === job) this.progress = progress;
        });
      if (!this.alive || this.job !== job) return;
      const preview = await openMap(output.path, 1800, 2100000);
      if (!this.alive || this.job !== job) {
        await preview.release();
        return;
      }
      await this.show(preview, true, job);
      if (!this.alive || this.job !== job) return;
      this.result = output;
      this.output = output.size;
      this.saved = false;
      output = undefined;
    } catch (error) {
      if (!job.stopped) {
        const reason = (error as Error).message || '';
        if (reason.includes('CAPACITY')) this.toast('图片超出设备处理能力，请换一张较小的图片');
        else if (reason.includes('MASK_')) this.toast('涂抹范围过大或过于复杂，请缩小选区');
        else this.toast('未能完成处理，请检查可用空间后重试');
      }
    } finally {
      if (output) await output.discard();
      if (this.alive && this.job === job) {
        this.job = undefined;
        this.busy = false;
        this.animateSheet();
      }
    }
  }

  private async edit(): Promise<void> {
    if (!this.source || !this.result || this.saving || this.reading) return;
    this.reading = true;
    try {
      const src = this.source;
      await this.show(await openPhoto(this.context(), src.uri, src.sample, 1600, 1800000), false);
      if (!this.alive) return;
      await this.result.discard();
      this.result = undefined;
      this.output = '';
    } catch {
      this.toast('无法重新读取原图');
    } finally {
      this.reading = false;
    }
  }

  private async save(): Promise<void> {
    if (!this.result || this.saving || this.reading) return;
    this.saving = true;
    try {
      if (await saveToGallery(this.context(), this.result.path)) {
        this.saved = true;
        this.toast('已保存到图库');
      }
    } catch {
      this.toast('未保存，可再次尝试');
    } finally {
      this.saving = false;
      if (!this.alive) this.result?.discard();
    }
  }

  private widthOfPhoto(): number {
    return Math.max(1, Math.min(this.availableW - 6, (this.availableH - 6) * this.aspect));
  }

  private label(): string {
    if (!this.source || !this.upscale || !this.factor || this.output) return this.inputSize;
    try {
      const w = this.source.width;
      const h = this.source.height;
      const target = superSize(w, h, this.factor, this.limited);
      return this.inputSize + '  →  ' + ((this.aspect > 1) !== (w > h) ?
        target.height + ' × ' + target.width : target.width + ' × ' + target.height);
    } catch {
      return '预计尺寸超出设备能力';
    }
  }

  @Builder
  private options() {
    Stack({ alignContent: Alignment.Start }) {
      Column().width('50%').height(44).backgroundColor($r('app.color.raised')).borderRadius(22)
        .translate({ x: this.upscale ? '100%' : 0 }).animation(spring(this.reduced))
      Row() {
        Action({ label: '涂抹修补', icon: $r('sys.symbol.wand_and_stars'), span: '100%',
          action: () => this.switchTool(false) }).layoutWeight(1)
        Action({ label: '图片超分', icon: $r('sys.symbol.picture'), span: '100%',
          action: () => this.switchTool(true) }).layoutWeight(1)
      }.width('100%')
    }.padding(4).width('100%').borderRadius(28).backgroundColor($r('app.color.surface'))
  }

  @Builder
  private stage() {
    Stack() {
      if (this.aspect > 0) {
        Column().width(this.widthOfPhoto() + 2 * GUTTER).height(this.widthOfPhoto() / this.aspect + 2 * GUTTER)
          .drawModifier(this.sheet).hitTestBehavior(HitTestMode.None)
        if (!this.upscale && !this.busy && !this.output) {
          BrushOverlay({ brush: this.brush, diameter: this.diameter, revision: this.revision,
            changed: () => this.strokes = this.brush.count })
            .width(this.widthOfPhoto()).height(this.widthOfPhoto() / this.aspect).borderRadius(6).clip(true)
        }
      } else {
        Column({ space: 15 }) {
          SymbolGlyph(this.upscale ? $r('sys.symbol.picture') : $r('sys.symbol.wand_and_stars'))
            .fontSize(46).fontColor([$r('app.color.primary')])
            .rotate({ angle: this.upscale ? 0 : -12 }).animation(spring(this.reduced))
          Text(this.upscale ? '放大照片，增强细节' : '涂抹想要移除的部分')
            .fontColor($r('app.color.ink')).fontSize(19).fontWeight(FontWeight.Medium)
          Text(this.upscale ? '二次元放大 4 倍，现实照片放大 2 倍' : '按原尺寸修补，保留完整画面')
            .fontColor($r('app.color.muted')).fontSize(14)
          Action({ label: '选择照片', icon: $r('sys.symbol.plus'), tone: Tone.Primary, span: 164, tall: 52,
            waiting: this.reading, action: () => this.pick() }).margin({ top: 12 })
        }.width('100%').height('90%').backgroundColor($r('app.color.raised')).borderRadius(27)
          .justifyContent(FlexAlign.Center)
      }
    }.width('100%').layoutWeight(1).margin({ top: 10, bottom: 8 })
    .onAreaChange((_old: Area, area: Area) => {
      this.availableW = Number(area.width);
      this.availableH = Number(area.height);
    })
  }

  @Builder
  private controls() {
    if (this.busy) {
      Text((this.upscale ? '正在超分  ' : '正在修补  约 ') + Math.floor(this.progress) + '%')
        .fontColor($r('app.color.ink')).fontSize(17).fontWeight(FontWeight.Medium)
      Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
        .width('80%').color($r('app.color.primary')).style({ strokeWidth: 4, enableSmoothEffect: !this.reduced })
      Text('可短时切到后台，请勿退出应用').fontColor($r('app.color.muted')).fontSize(13)
      Action({ label: '取消处理', textOnly: true, span: 120, action: () => this.stop() })
    } else if (this.output) {
      Text(this.output + '  ·  JPEG').fontColor($r('app.color.muted')).fontSize(14)
      Action({ label: this.saved ? '已保存 · 返回照片墙' : '保存到图库', textOnly: true, span: '100%', tall: 52,
        tone: Tone.Primary, blocked: this.reading, waiting: this.saving,
        action: () => { if (this.saved) this.close(); else this.save(); } })
      Action({ label: '重新编辑', textOnly: true, span: 140, blocked: this.saving, waiting: this.reading,
        action: () => this.goBack() })
    } else if (this.aspect > 0) {
      Text(this.label()).fontSize(13).fontColor($r('app.color.muted')).maxLines(1)
      if (this.upscale) {
        Text(this.scanning ? 'IsACG v2 正在识别' : this.feedback || '选择图片风格')
          .fontSize(15).fontColor($r('app.color.ink')).fontWeight(FontWeight.Medium)
        Row({ space: 10 }) {
          Action({ label: '二次元 · 4×', span: '100%', textOnly: true, blocked: this.scanning,
            tone: this.factor === 4 ? Tone.Selected : Tone.Secondary, action: () => this.selectFactor(4) }).layoutWeight(1)
          Action({ label: '现实 · 2×', span: '100%', textOnly: true, blocked: this.scanning,
            tone: this.factor === 2 ? Tone.Selected : Tone.Secondary, action: () => this.selectFactor(2) }).layoutWeight(1)
        }.width('100%')
      } else {
        Row({ space: 6 }) {
          Text('笔刷').fontSize(14).fontColor($r('app.color.ink'))
          Slider({ min: 1, max: 28, step: 1, value: this.diameter, style: SliderStyle.InSet })
            .layoutWeight(1).selectedColor($r('app.color.primary')).onChange((value: number) => this.diameter = value)
          Text(this.diameter + '%').fontSize(13).width(40).fontColor($r('app.color.muted'))
        }.width('100%').height(32)
        Row({ space: 6 }) {
          Text(this.strokes ? this.strokes + ' 笔' : '直接在图上涂抹')
            .fontSize(14).fontColor($r('app.color.muted')).layoutWeight(1)
          Action({ label: '撤销', textOnly: true, span: 68, blocked: !this.strokes, tone: Tone.Secondary,
            action: () => this.clear(true) })
          Action({ label: '清空', textOnly: true, span: 68, blocked: !this.strokes, tone: Tone.Secondary,
            action: () => this.clear(false) })
        }.width('100%')
      }
      Action({ label: this.upscale ? '开始超分' : '开始修补', textOnly: true, tone: Tone.Primary,
        span: '100%', tall: 52, blocked: this.reading || (this.upscale ? this.scanning || !this.factor : !this.strokes),
        action: () => this.run() })
    } else {
      Text('或试用内置样片').fontSize(13).fontColor($r('app.color.muted'))
      Row({ space: 12 }) {
        Action({ label: '水下仰望', textOnly: true, span: 114, tone: Tone.Secondary,
          blocked: this.reading, action: () => this.pick(0) })
        Action({ label: '悉尼港湾', textOnly: true, span: 114, tone: Tone.Secondary,
          blocked: this.reading, action: () => this.pick(2) })
      }
      Text('仅在本机处理，结果不会加入照片墙').fontSize(12).fontColor($r('app.color.muted')).margin({ top: 12 })
    }
  }

  build() {
    Column() {
      Row({ space: 4 }) {
        Action({ icon: $r('sys.symbol.chevron_backward'), hint: '返回', action: () => this.goBack() })
        Text(this.output ? (this.upscale ? '超分结果' : '修补结果') : '小工具箱')
          .fontSize(22).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).layoutWeight(1)
        if (this.aspect && !this.busy && !this.output) {
          Action({ label: '换图', textOnly: true, span: 68, waiting: this.reading, action: () => this.pick() })
        }
      }.width('100%').height(60).padding({ left: 8, right: 12 })
      Column() {
        if (!this.busy && !this.output) {
          this.options()
        }
        this.stage()
        Column({ space: 12 }) {
          this.controls()
        }.width('100%').padding({ bottom: 16 }).transition(reveal(this.reduced, 12))
      }.width('100%').constraintSize({ maxWidth: 630 }).layoutWeight(1).padding({ left: 18, right: 18 })
    }.width('100%').height('100%').padding(this.insets).backgroundColor($r('app.color.canvas'))
      .transition(reveal(this.reduced, 28))
  }
}
