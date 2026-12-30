import { common } from '@kit.AbilityKit';
import { displaySync } from '@kit.ArkGraphics2D';
import { CardPose } from '../model/ComposerMotion';
import { samples } from '../model/Photo';
import { cover, openPhoto } from '../services/Images';
import { Action, Tone, reveal, spring } from './Actions';
import { PhotoSheet } from './PhotoSheet';

@Component
struct EffectDemo {
  @StorageProp('dots') @Watch('play') dots: boolean = false;
  @StorageProp('foreground') @Watch('play') visible: boolean = true;
  @StorageProp('reduceMotion') @Watch('play') reduced: boolean = false;
  @State private loaded: boolean = false;
  private readonly sheet: PhotoSheet = new PhotoSheet();
  private readonly pose: CardPose = new CardPose();
  private alive: boolean = false;
  private sync?: displaySync.DisplaySync;
  private lastFrame: number = 0;
  private remaining: number = 0;

  private readonly paint = (info: displaySync.IntervalInfo): void => {
    if (!this.alive) return;
    const elapsed = this.lastFrame > 0 ? (info.timestamp - this.lastFrame) * 1e-9 : 1 / 60;
    this.lastFrame = info.timestamp;
    this.remaining -= Math.max(0, elapsed);
    const moving = this.visible && !this.reduced && this.remaining > 0;
    this.sheet.animate(this.pose, 15, this.reduced, moving, this.dots, elapsed);
    if (!moving) this.sync?.stop();
  };

  private play(): void {
    if (!this.alive || !this.loaded) return;
    this.lastFrame = 0;
    this.remaining = 4.95;
    this.sheet.animate(this.pose, 15, this.reduced, false, this.dots, 0);
    if (!this.visible || this.reduced) this.sync?.stop();
    if (this.visible && !this.reduced) this.sync?.start();
  }

  aboutToAppear(): void {
    this.alive = true;
    this.pose.progress = 1;
    const ui = this.getUIContext();
    this.sheet.configure(ui.vp2px(1), 0x30ffffff, 0, 0);
    try {
      this.sync = displaySync.create();
      this.sync.on('frame', this.paint);
      this.sync.setExpectedFrameRateRange({ min: 60, expected: 60, max: 60 });
    } catch {}
    const ctx = ui.getHostContext() as common.UIAbilityContext;
    openPhoto(ctx, '', samples()[1], 980).then((photo) => {
      if (!this.alive) {
        photo.release().catch(() => {});
        return;
      }
      this.sheet.show(photo, 16 / 9, false);
      this.loaded = true;
      this.play();
    }).catch(() => {});
  }

  aboutToDisappear(): void {
    this.alive = false;
    this.sync?.stop();
    this.sync?.off('frame', this.paint);
    this.sheet.dispose();
  }

  build() {
    Stack() {
      if (!this.loaded) {
        Image(cover(samples()[1])).width('100%').height('100%').objectFit(ImageFit.Cover)
          .borderRadius(15).draggable(false).accessibilityLevel('no')
      }
      Column().width('100%').height('100%').drawModifier(this.sheet)
    }
    .width('100%').aspectRatio(16 / 9)
    .onClick(() => this.play()).accessibilityText('重播处理效果')
  }
}

@Component
export struct Settings {
  @StorageProp('windowInsets') private insets: Padding = { top: 0, bottom: 0 };
  @StorageProp('reduceMotion') reduced: boolean = false;
  @StorageProp('alwaysAsk') always: boolean = false;
  @StorageProp('autoStyle') autoStyle: boolean = true;
  @StorageProp('limitSize') limited: boolean = true;
  @StorageProp('dots') dots: boolean = false;
  @StorageProp('systemReduced') systemReduced: boolean = false;
  @StorageProp('animations') animations: boolean = true;
  @StorageProp('extraDepth') extraDepth: boolean = false;
  @StorageProp('backend') backend: number = 0;
  @State private hardware: string = '';
  @State private recent: string = '';
  change: (option: string, value: boolean | number) => void = () => {};
  close: () => void = () => {};
  about: () => void = () => {};

  private active: boolean = false;

  aboutToAppear(): void {
    this.active = true;
    this.probeHardware();
  }

  aboutToDisappear(): void {
    this.active = false;
  }

  private async probeHardware(): Promise<void> {
    try {
      const engine = (await import('libspatial.so')).default;
      const hardware = await engine.capabilities();
      if (this.active) {
        this.hardware = hardware;
        this.recent = engine.lastInference();
      }
    } catch {}
  }

  @Builder
  private caption(title: string) {
    Text(title).width('100%').padding({ left: 13 }).fontSize(14).fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.primary'))
  }

  private enabledOption(key: string): boolean {
    if (key === 'autoStyle') return this.autoStyle;
    if (key === 'animations') return this.animations;
    if (key === 'extraDepth') return this.extraDepth;
    return key === 'alwaysAsk' ? this.always : this.limited;
  }

  private optionText(key: string): string {
    if (key === 'animations') {
      if (this.systemReduced) return '系统已开启减弱动态效果，将优先遵循系统设置';
      return this.animations ? '开启悬浮、回弹、转场和处理特效' : '仅保留手势和感应预览';
    }
    if (key === 'extraDepth') return this.extraDepth ? '视差最高 200%，大幅倾斜时边缘可能失真' : '将预览和导出的视差上限从 100% 提高到 200%';
    if (key === 'autoStyle') return this.autoStyle ? 'IsACG v2 逐张识别，置信度低于 85% 时手选' : '手动选择二次元或现实风格';
    if (key === 'alwaysAsk') return this.always ? '每次导入都可选择是否放大' : '仅在短边小于屏幕宽度时询问';
    return this.limited ? '长边最多 4096 像素，保持原比例' : '按原生倍率输出，超出设备能力时跳过该张';
  }

  private canSelect(mode: number): boolean {
    if (mode === 1) return this.hardware.includes('NPU ·');
    if (mode === 2) return this.hardware.includes('Vulkan ·');
    return true;
  }

  private async chooseBackend(mode: number): Promise<void> {
    if (mode === this.backend || !this.canSelect(mode)) return;
    if (mode === 2) {
      try {
        const answer = await this.getUIContext().getPromptAction().showDialog({
          title: '启用 Vulkan 加速？',
          message: '推理会与界面绘制共用 GPU，可能导致严重卡顿、发热或耗时增加。Mali-G610 尤其明显。可随时改回自动。',
          buttons: [{ text: '取消', color: $r('app.color.primary') }, { text: '仍要启用', color: $r('app.color.danger') }]
        });
        if (!this.active || answer.index !== 1) return;
      } catch {
        return;
      }
    }
    this.change('backend', mode);
  }

  @Builder
  private processor(mode: number, title: string, hint: string) {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row({ space: 12 }) {
        Column({ space: 4 }) {
          Text(title).fontSize(16).fontWeight(FontWeight.Medium)
            .fontColor(this.backend === mode ? $r('app.color.primary') : $r('app.color.ink'))
          Text(this.canSelect(mode) ? hint : (this.hardware ? '本机未检测到该处理器' : '正在检测硬件'))
            .fontSize(13).lineHeight(19)
            .fontColor(mode === 2 && this.canSelect(mode) ? $r('app.color.danger') : $r('app.color.muted'))
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.checkmark_circle_fill')).fontSize(22)
          .fontColor([$r('app.color.primary')]).opacity(this.backend === mode ? 1 : 0)
          .scale({ x: this.backend === mode ? 1 : 0.5, y: this.backend === mode ? 1 : 0.5 })
          .animation(spring(this.reduced, 0.34, 0.64))
      }.width('100%').padding({ top: 13, bottom: 13, left: 18, right: 18 })
    }
    .width('100%').padding(0).borderRadius(18)
    .backgroundColor(this.backend === mode ? $r('app.color.tint') : Color.Transparent)
    .enabled(this.canSelect(mode)).accessibilityText(title + (this.backend === mode ? '，已选择' : '') + '，' + hint)
    .onClick(() => this.chooseBackend(mode))
  }

  @Builder
  private option(title: string, key: string) {
    Row({ space: 12 }) {
      Column({ space: 5 }) {
        Text(title).fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
        Text(this.optionText(key))
          .fontSize(13).lineHeight(19).fontColor($r('app.color.muted'))
      }
      .alignItems(HorizontalAlign.Start).layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.enabledOption(key) })
        .selectedColor($r('app.color.primary')).accessibilityText(title)
        .onChange((value: boolean) => this.change(key, value))
    }
    .width('100%').padding({ top: 16, bottom: 16, left: 18, right: 14 })
  }

  @Builder
  private effect(dots: boolean) {
    Button({ type: ButtonType.Capsule, stateEffect: true }) {
      Row({ space: 6 }) {
        SymbolGlyph(dots ? $r('sys.symbol.dot_grid_2x2') : $r('sys.symbol.waveform'))
          .fontSize(18).fontColor([dots === this.dots ? $r('app.color.primary') : $r('app.color.muted')])
        Text(dots ? '点阵' : '水波').fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor(dots === this.dots ? $r('app.color.primary') : $r('app.color.muted'))
      }
    }
    .layoutWeight(1).height(41).backgroundColor(Color.Transparent)
    .onClick(() => this.change('dots', dots))
    .accessibilityText((dots ? '点阵' : '水波') + (this.dots === dots ? '，已选择' : ''))
  }

  build() {
    Column() {
      Row({ space: 5 }) {
        Action({ icon: $r('sys.symbol.chevron_backward'), hint: '返回照片墙', action: this.close })
        Text('设置').fontColor($r('app.color.ink')).fontSize(22).fontWeight(FontWeight.Medium)
      }.width('100%').padding({ top: 7, bottom: 10, left: 8 })
      Scroll() {
        Column({ space: 10 }) {
          this.caption('界面与预览')
          Column() {
            this.option('界面动效', 'animations')
            Divider().width('89%').color($r('app.color.surface'))
            this.option('增加景深', 'extraDepth')
          }.width('100%').backgroundColor($r('app.color.raised')).borderRadius(22).margin({ bottom: 10 })
          if (!this.reduced) {
            this.caption('处理动效')
            Column({ space: 8 }) {
              EffectDemo()
              Stack({ alignContent: Alignment.Start }) {
                Column().width('50%').height(41).backgroundColor($r('app.color.raised')).borderRadius(22)
                  .translate({ x: this.dots ? '100%' : 0 })
                  .animation(spring(this.reduced, 0.38, 0.66))
                Row() {
                  this.effect(false)
                  this.effect(true)
                }.width('100%')
              }
              .width('100%').padding(4).borderRadius(25).backgroundColor($r('app.color.surface'))
            }.padding({ left: 9, right: 9, top: 9, bottom: 12 })
            .width('100%').backgroundColor($r('app.color.raised')).borderRadius(23).margin({ bottom: 10 })
          }
          this.caption('图片超分')
          Column() {
            this.option('总是询问是否超分', 'alwaysAsk')
            Divider().width('89%').color($r('app.color.surface'))
            this.option('自动识别图片风格', 'autoStyle')
            Divider().width('89%').color($r('app.color.surface'))
            this.option('超分大小限制', 'limitSize')
          }.width('100%').backgroundColor($r('app.color.raised')).borderRadius(22).margin({ bottom: 10 })
          this.caption('神经网络处理器')
          Column() {
            this.processor(0, '自动', '优先 NPU，按兼容性和流畅度选择 Vulkan 或 CPU')
            this.processor(1, 'NPU', '高精景深和超分优先尝试 NNRt，不支持时用 CPU')
            this.processor(2, 'Vulkan · GPU', '可能造成界面卡顿或发热，不兼容时用 CPU')
            this.processor(3, 'CPU', '只用 ncnn 的 CPU 推理，避免占用图形队列')
          }.padding(5).width('100%').backgroundColor($r('app.color.raised')).borderRadius(22).margin({ bottom: 10 })
          this.caption('本机处理')
          Column() {
            if (this.hardware) {
              Row() {
                Text('检测到的硬件').fontSize(15).fontColor($r('app.color.ink')).layoutWeight(1)
                Text(this.hardware).fontSize(12).lineHeight(19).fontColor($r('app.color.muted')).textAlign(TextAlign.End)
                  .constraintSize({ maxWidth: '69%' })
              }.width('100%').padding({ top: 14, bottom: 12, left: 18, right: 18 })
              if (this.recent) {
                Row() {
                  Text('最近使用').fontSize(15).fontColor($r('app.color.ink')).layoutWeight(1)
                  Text(this.recent).fontSize(12).lineHeight(19).fontColor($r('app.color.muted')).textAlign(TextAlign.End)
                    .constraintSize({ maxWidth: '69%' })
                }.width('100%').padding({ bottom: 12, left: 18, right: 18 })
              }
              Text('设置对下一次处理生效。不同模型的硬件支持可能不同，实际使用情况以上方记录为准。')
                .fontSize(12).lineHeight(18).fontColor($r('app.color.muted'))
                .width('100%').padding({ left: 18, right: 18, bottom: 14 })
              Divider().width('89%').color($r('app.color.surface'))
            }
            Row() {
              Text('关于空间照片').fontSize(16).fontColor($r('app.color.ink')).layoutWeight(1)
              SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.muted')])
            }.width('100%').height(55).padding({ left: 18, right: 18 }).onClick(this.about)
          }.width('100%').backgroundColor($r('app.color.raised')).borderRadius(22)
          Text('完全离线，照片永不上传。所有 AI 计算均在你的设备上完成。')
            .fontSize(12).lineHeight(18).fontColor($r('app.color.muted')).width('100%').padding({ left: 14, right: 14 })
        }
        .width('100%').constraintSize({ maxWidth: 515 }).padding({ top: 6, left: 17, right: 17, bottom: 32 })
      }
      .layoutWeight(1).width('100%').scrollBar(BarState.Off).edgeEffect(EdgeEffect.Spring)
    }
    .width('100%').height('100%').padding(this.insets).backgroundColor($r('app.color.canvas')).transition(reveal(this.reduced, 30))
  }
}
