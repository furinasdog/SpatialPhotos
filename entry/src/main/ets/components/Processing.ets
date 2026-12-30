import { AttributeUpdater } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { image } from '@kit.ImageKit';
import { Photo, clamp } from '../model/Photo';
import { CardPose, Quality, controlsChanged } from '../model/ComposerMotion';
import { Phase, label } from '../model/ImportPlan';
import { FrameSink } from '../services/ImportJob';
import { openPhoto } from '../services/Images';
import { ComposerDriver } from '../services/ComposerDriver';
import { Action, Tone, ease, spring } from './Actions';
import { GUTTER, PhotoSheet } from './PhotoSheet';
import { ModeAction } from './ModeAction';

// Apply only transform attributes on display ticks. Geometry, text and
// accessibility stay in the declarative tree and change on layout or UI events.
class CardTransform extends AttributeUpdater<StackAttribute> {
  private readonly paint: (target: StackAttribute) => void;

  constructor(paint: (target: StackAttribute) => void) {
    super();
    this.paint = paint;
  }

  initializeModifier(target: StackAttribute): void {
    this.paint(target);
  }

  refresh(): void {
    const node = this.attribute;
    if (node) this.paint(node);
  }
}

@Component
export struct Processing {
  @StorageProp('windowInsets') private insets: Padding = { top: 0, bottom: 0 };
  @StorageProp('reduceMotion') @Watch('layoutChanged') reduced: boolean = false;
  @StorageProp('dots') dots: boolean = false;
  @StorageProp('alwaysAsk') alwaysAsk: boolean = false;
  @StorageProp('limitSize') limitSize: boolean = true;
  @StorageProp('foreground') @Watch('visibilityChanged') foreground: boolean = true;
  @Prop uri: string;
  @Prop @Watch('phaseChanged') phase: Phase;
  @Prop compact: boolean = false;
  @Prop quality: Quality = Quality.None;
  @Prop eligible: number = 0;
  @Prop progress: number = 0;
  @Prop index: number = 1;
  @Prop count: number = 1;
  @Prop factor: number = 1;
  @Prop resolution: string = '';
  @Prop reprocess: boolean = false;
  @Prop scanning: boolean = false;
  @Prop styleMessage: string = '';
  @Prop estimated: boolean = false;
  @Require frames: FrameSink;
  resume: () => void = () => {};
  source?: Photo;
  cancel: () => void = () => {};
  choose: (mode: Quality) => void = () => {};
  leave: () => void = () => {};
  private pose: CardPose = new CardPose();
  @State private controls: CardPose = new CardPose();
  @State private exitFraction: number = 0;
  @State private map?: image.PixelMap = undefined;
  @State private aspect: number = 1;
  @State private stageW: number = 360;
  @State private stageH: number = 490;
  @State private failed: boolean = false;
  private readonly sheet: PhotoSheet = new PhotoSheet();
  private live: boolean = false;
  private readonly stages: string[] = ['', '', '', '保留原图', '读取照片', '正在超分', '超分完成',
    '生成景深', '生成高精景深', '补全遮挡区域', '保存照片', '生成缩略图', '空间效果', '加入照片墙', '已完成'];
  private readonly cardShadow: CardTransform = new CardTransform((node: StackAttribute) => {
    node.translate({ x: -this.pose.x * 0.085, y: 11 * this.pose.lift })
      .opacity(this.opposite() * (0.78 + 0.19 * this.pose.lift));
  });
  private readonly tiltX: CardTransform = new CardTransform((node: StackAttribute) => {
    node.rotate({ x: 1, y: 0, z: 0, angle: this.pose.pitch * this.opposite(), perspective: 880 });
  });
  private readonly tiltY: CardTransform = new CardTransform((node: StackAttribute) => {
    const scale = this.cardScale();
    node.rotate({ x: 0, y: 1, z: 0, angle: this.pose.yaw * this.opposite(), perspective: 880 })
      .scale({ x: scale, y: scale });
  });
  private readonly positionCard: CardTransform = new CardTransform((node: StackAttribute) => {
    node.rotate({ angle: this.pose.roll * this.opposite() })
      .translate({ x: this.offsetX(), y: this.offsetY() });
  });
  private readonly driver: ComposerDriver = new ComposerDriver((frame: CardPose, elapsed: number) => {
    if (!this.live) return;
    this.pose = frame;
    if (controlsChanged(this.controls, frame)) this.controls = frame;
    if (frame.end !== this.exitFraction) this.exitFraction = frame.end;
    this.cardShadow.refresh();
    this.tiltX.refresh();
    this.tiltY.refresh();
    this.positionCard.refresh();
    const running = this.isWorking() && this.phase !== Phase.Enhanced && this.phase < Phase.Reveal;
    this.sheet.animate(frame, this.radius(), this.reduced, running, this.dots, elapsed);
  }, (mode: Quality) => {
    if (this.live && !this.isWorking()) this.choose(mode);
  }, () => {
    if (this.live && this.phase === Phase.Done) this.leave();
  });

  aboutToAppear(): void {
    this.live = true;
    const resources = this.getUIContext().getHostContext()!.resourceManager;
    this.sheet.configure(this.getUIContext().vp2px(1), resources.getColorSync($r('app.color.rim').id),
      resources.getColorSync($r('app.color.primary').id), resources.getColorSync($r('app.color.detail').id));
    this.frames.display = (map: image.PixelMap, aspect: number, reveal: boolean): void => {
      if (!this.live) {
        map.release().catch(() => {});
        return;
      }
      this.sheet.show(map, aspect, reveal);
      this.map = map;
      if (Math.abs(this.aspect - aspect) > 0.012) {
        this.getUIContext().animateTo(spring(this.reduced, 0.45, 0.8), () => this.aspect = aspect);
      } else {
        this.aspect = aspect;
      }
    };
    this.layoutChanged();
    this.visibilityChanged();
    this.prepare();
  }

  aboutToDisappear(): void {
    this.live = false;
    this.frames.display = undefined;
    this.driver.destroy();
    this.sheet.dispose();
  }

  private visibilityChanged(): void {
    this.driver.visible(this.foreground);
  }

  private phaseChanged(): void {
    if (this.phase === Phase.Done) this.driver.finish();
    else if (!this.isWorking()) this.driver.reoffer();
  }

  private layoutChanged(): void {
    this.driver.configure(this.stageW, this.stageH, this.reduced);
  }

  private async prepare(): Promise<void> {
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    let map: image.PixelMap | undefined = undefined;
    try {
      map = await openPhoto(ctx, this.uri, this.source, 1480, 1460000);
      const info = await map.getImageInfo();
      if (!this.live) return;
      this.aspect = info.size.width / info.size.height;
      this.sheet.show(map, this.aspect, false);
      this.map = map;
      map = undefined;
      this.driver.ready();
      if (this.phase === Phase.Staging) {
        this.driver.resumeWork(this.quality);
        this.resume();
      }
    } catch {
      if (this.live) this.failed = true;
    } finally {
      if (map) await map.release().catch(() => {});
    }
  }

  private isWorking(): boolean {
    return this.phase >= Phase.Staging;
  }

  private isFast(): boolean {
    return this.quality === Quality.Fast;
  }

  private accent(): Resource {
    return (this.isWorking() ? this.quality > 0 : this.controls.direction > 0) ? $r('app.color.detail') : $r('app.color.primary');
  }

  private cardWidth(): number {
    return Math.min(520, this.stageW * 0.842, this.stageH * 0.845 * this.aspect);
  }

  private tileWidth(): number {
    if (!this.compact) return this.stageW - 24;
    const count = this.stageW >= 940 ? 5 : (this.stageW >= 610 ? 4 : 3);
    return (this.stageW - 24 - 8 * (count - 1)) / count;
  }

  private tileHeight(): number {
    return this.tileWidth() / (this.compact ? 1 : clamp(this.aspect, 1.04, 1.84));
  }

  private surfaceW(): number {
    return this.cardWidth() * (1 - this.exitFraction) + this.tileWidth() * this.exitFraction;
  }

  private surfaceH(): number {
    return this.cardWidth() / this.aspect * (1 - this.exitFraction) + this.tileHeight() * this.exitFraction;
  }

  private opposite(): number {
    return Math.max(0, 1 - this.exitFraction);
  }

  private radius(): number {
    return Math.min(this.surfaceW() * 0.12, this.surfaceH() * 0.12, 21 - this.exitFraction * (this.compact ? 9 : 3));
  }

  private cardScale(): number {
    return this.pose.scale * this.opposite() + this.exitFraction;
  }

  private offsetX(): number {
    return this.pose.x * this.opposite() + (this.compact ? (12 + this.tileWidth() / 2 - this.stageW / 2) * this.exitFraction : 0);
  }

  private offsetY(): number {
    const air = Math.min(18, Math.max(0, (this.stageH - this.cardWidth() / this.aspect) * 0.09));
    return (this.pose.y + air) * this.opposite() + (10 + (this.tileHeight() - this.stageH) / 2) * this.exitFraction;
  }

  private title(): string {
    if (this.scanning) return '识别图片风格';
    if (this.phase === Phase.UpscaleChoice) return '提升分辨率';
    if (this.phase === Phase.Style) return '选择图片风格';
    if (!this.isWorking()) return this.count > 1 ? '批量生成' : '生成空间照片';
    if (this.phase === Phase.Upscale || this.phase === Phase.Enhanced) {
      return this.factor === 4 ? '二次元超分' : '现实超分';
    }
    return this.isFast() ? '快速生成' : '高精生成';
  }

  private hint(): string {
    if (this.controls.ready !== Quality.None) {
      return '松手，选择' + label(this.phase, this.controls.ready);
    }
    if (this.phase === Phase.UpscaleChoice) {
      if (this.alwaysAsk) return this.count > 1 ? '整批照片统一选择是否超分' : '是否在生成景深前提升分辨率';
      return this.count > 1 ? '仅提升短边不足屏宽的 ' + this.eligible + ' 张' : '照片短边小于屏幕宽度';
    }
    if (this.phase === Phase.Style && this.styleMessage) return this.styleMessage;
    if (this.phase === Phase.Style) return this.limitSize ? '先超分，再生成景深 · 长边最多 4096 像素' : '使用原生倍率，超出设备能力的照片将跳过';
    if (this.count > 1) return '左右滑动一次，应用到整批照片';
    return this.reprocess ? '左右滑动照片，另存为新版本' : '左右滑动照片，选择生成方式';
  }

  private progressLabel(): string {
    if (this.scanning) return Math.floor(this.progress) + '%';
    if (this.phase === Phase.Enhanced) return this.resolution;
    if (this.phase === Phase.Done) return '100%';
    return (this.estimated ? '约 ' : '') + Math.floor(this.progress) + '%';
  }

  @Builder
  private card() {
    // Reuse the blurred shadow. Animate only the position and opacity instead
    // of changing the blur kernel on every frame of a long-running job.
    Stack() {
      Stack() {
        Stack().width('91%').height('89%').borderRadius(this.radius())
          .backgroundColor($r('app.color.card_shadow'))
          .shadow({ radius: 31, color: $r('app.color.card_shadow'), offsetY: 10 })
          .renderGroup(true)
          .attributeModifier(this.cardShadow)
        Column()
          .width('100%').height('100%')
          .drawModifier(this.sheet)
          .renderGroup(true)
          .accessibilityText('所选照片')
      }
      .width(this.surfaceW() + 2 * GUTTER).height(this.surfaceH() + 2 * GUTTER)
      .attributeModifier(this.tiltX)
    }
    .width(this.surfaceW() + 2 * GUTTER).height(this.surfaceH() + 2 * GUTTER)
    .attributeModifier(this.tiltY)
    .opacity(this.controls.opacity)
    .hitTestBehavior(HitTestMode.None)
  }

  @Builder
  private stage() {
    Stack() {
      if (this.map) {
        Stack() {
          this.card()
        }
        .width('100%').height('100%')
        .attributeModifier(this.positionCard)
        .hitTestBehavior(HitTestMode.None)
      } else if (this.failed) {
        Text('无法读取图片，请换一张照片').fontSize(16).fontColor($r('app.color.muted'))
      } else {
        LoadingProgress().width(32).height(32).color($r('app.color.primary'))
      }
    }
    .layoutWeight(1).width('100%')
    .onAreaChange((_old: Area, a: Area) => {
      this.stageW = Math.max(1, Number(a.width));
      this.stageH = Math.max(1, Number(a.height));
      this.layoutChanged();
    })
    .hitTestBehavior(HitTestMode.Block)
    .onTouch((event: TouchEvent) => {
      if (!this.isWorking()) this.driver.touch(event);
    })
    .accessibilityText(this.isWorking() ? this.stages[this.phase] :
      '所选照片，左滑' + label(this.phase, -1) + '，右滑' + label(this.phase, 1))
  }

  @Builder
  private mode(side: Quality) {
    ModeAction({ side: side, phase: this.phase, affinity: this.controls.direction, emphasis: this.controls.emphasis,
      ready: this.controls.ready, active: !!this.map && !this.isWorking(),
      select: (value: Quality) => this.driver.tap(value) })
      .layoutWeight(1)
      .translate({ x: this.reduced ? 0 : side * -50 * this.controls.progress, y: 14 * (1 - this.controls.opacity) })
  }

  @Builder
  private footer() {
    Stack() {
      if (this.failed) {
        Action({ label: '返回', textOnly: true, tone: Tone.Secondary, span: 116, action: this.cancel })
      } else {
        if (!this.isWorking() || this.controls.progress < 0.999) {
          Column({ space: 23 }) {
            Text(this.hint())
              .fontColor(this.controls.ready === Quality.None ? $r('app.color.muted') : this.accent())
              .fontSize(14).fontWeight(FontWeight.Medium).maxLines(1)
              .scale({ x: 1 + 0.055 * this.controls.emphasis, y: 1 + 0.055 * this.controls.emphasis })
              .translate({ x: this.controls.direction * 10 })
            Row({ space: 16 }) {
              this.mode(Quality.Fast)
              this.mode(Quality.High)
            }
            .width('100%')
          }
          .width('100%')
          .opacity(this.controls.opacity * (1 - this.controls.progress))
          .enabled(!this.isWorking())
          .accessibilityLevel(this.isWorking() ? 'no-hide-descendants' : 'auto')
        }
        if (this.isWorking()) {
          Column({ space: 9 }) {
            Row({ space: 8 }) {
              SymbolGlyph(this.phase === Phase.Done ? $r('sys.symbol.checkmark_circle_fill') :
                (this.isFast() ? $r('sys.symbol.bolt_1') : $r('sys.symbol.wand_and_stars')))
                .fontSize(19).fontColor([this.accent()])
                .rotate({ angle: this.phase * 6 - 18 }).animation(spring(this.reduced, 0.4, 0.55))
              Text(this.scanning ? '正在识别风格' : this.stages[this.phase]).fontSize(17).fontWeight(FontWeight.Medium)
                .fontColor($r('app.color.ink')).maxLines(1)
              Text(this.progressLabel()).fontSize(14).fontWeight(FontWeight.Medium).fontColor(this.accent())
            }
            Progress({ value: this.progress, total: 100, type: ProgressType.Linear })
              .width('76%').constraintSize({ maxWidth: 290 }).color(this.accent())
              .backgroundColor($r('app.color.surface'))
              .style({ strokeWidth: 4, enableSmoothEffect: !this.reduced })
              .animation(ease(this.reduced, 350))
            Text(this.scanning ? 'IsACG v2 · 本机识别，请勿退出应用' : '可短时切到后台，请勿退出应用')
              .fontSize(12).fontColor($r('app.color.muted')).margin({ top: 2 })
              .opacity(this.phase === Phase.Done ? 0 : 1)
            Action({ label: this.count > 1 ? '停止处理' : '取消', textOnly: true, tone: Tone.Plain, span: 108,
              action: this.cancel })
          }
          .width('100%')
          .opacity(this.controls.progress).translate({ y: (1 - this.controls.progress) * 24 })
        }
      }
    }
    .height(162).width('100%').constraintSize({ maxWidth: 510 }).padding({ left: 22, right: 22, bottom: 18 })
    .opacity(this.opposite())
  }

  build() {
    Stack() {
      Column().width('100%').height('100%').backgroundColor($r('app.color.canvas'))
        .opacity(this.opposite())
      Column() {
        Row({ space: 6 }) {
          Action({ icon: $r('sys.symbol.chevron_backward'), hint: this.isWorking() ? '取消处理' : '返回',
            action: this.cancel })
          Text(this.title())
            .fontSize(20).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink')).maxLines(1).layoutWeight(1)
          if (this.count > 1) {
            Text(this.isWorking() ? this.index + ' / ' + this.count : this.count + ' 张')
              .fontSize(14).fontWeight(FontWeight.Medium).fontColor($r('app.color.muted'))
          }
        }
        .width('100%').height(56).padding({ left: 10, right: 16 }).opacity(this.opposite())
        if (this.styleMessage && this.phase >= Phase.Reading && this.phase <= Phase.Enhanced) {
          Text(this.styleMessage).fontSize(14).fontColor($r('app.color.primary')).maxLines(1)
        }
        this.stage()
        this.footer()
      }
      .height('100%').width('100%').padding(this.insets)
    }
    .height('100%').width('100%')
    .transition(TransitionEffect.opacity(0).animation(ease(this.reduced, 175)))
  }
}
