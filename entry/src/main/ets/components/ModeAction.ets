import { Quality } from '../model/ComposerMotion';
import { Phase, label, subtitle } from '../model/ImportPlan';
import { clamp } from '../model/Photo';
import { spring, ease } from './Actions';

@Component
export struct ModeAction {
  @StorageProp('reduceMotion') reduced: boolean = false;
  @Prop phase: Phase = Phase.Choose;
  @Prop side: Quality = Quality.Fast;
  @Prop affinity: number = 0;
  @Prop emphasis: number = 0;
  @Prop ready: Quality = Quality.None;
  @Prop active: boolean = true;
  select: (mode: Quality) => void = () => {};
  @State private held: boolean = false;

  private accent(): Resource {
    return this.side === Quality.Fast ? $r('app.color.primary') : $r('app.color.detail');
  }

  private strength(): number {
    return clamp(this.side * this.affinity, 0, 1);
  }

  private zoom(): number {
    if (this.reduced) return 1;
    return 1 + this.strength() * (0.028 + 0.04 * this.emphasis) + Math.min(0, this.side * this.affinity) * 0.068;
  }

  @Builder
  private indicator() {
    Stack() {
      SymbolGlyph(this.side === Quality.Fast ? $r('sys.symbol.arrow_left') : $r('sys.symbol.arrow_right'))
        .fontSize(21).fontWeight(FontWeight.Medium).fontColor([this.accent()])
        .opacity(this.ready === this.side ? 0 : 1)
        .translate({ x: this.ready === this.side ? this.side * 10 : 0 })
        .animation(ease(this.reduced, 125))
      SymbolGlyph($r('sys.symbol.checkmark_circle_fill'))
        .fontSize(23).fontColor([this.accent()]).opacity(this.ready === this.side ? 1 : 0)
        .scale({ x: this.ready === this.side ? 1 : 0.36, y: this.ready === this.side ? 1 : 0.36 })
        .rotate({ angle: this.ready === this.side ? 0 : -38 * this.side })
        .animation(spring(this.reduced, 0.35, 0.56))
    }
    .width(30).height(32).translate({ x: this.reduced ? 0 : this.side * 4 * this.strength() })
  }

  build() {
    Button({ type: ButtonType.Normal, stateEffect: false }) {
      Stack() {
        Column().width('100%').height('100%').borderRadius(23)
          .backgroundColor(this.side === Quality.Fast ? $r('app.color.tint') : $r('app.color.detail_tint'))
          .opacity(this.held ? 1 : 0.16 + this.strength() * 0.84)
        Row({ space: 2 }) {
          if (this.side === Quality.Fast) {
            this.indicator()
          }
          Column({ space: 2 }) {
            Text(label(this.phase, this.side))
              .fontColor(this.accent()).fontWeight(FontWeight.Bold).fontSize(18).maxLines(1)
              .minFontSize(14).maxFontSize(18)
            Text(subtitle(this.phase, this.side))
              .fontColor($r('app.color.muted')).fontSize(12).maxLines(1).minFontSize(10).maxFontSize(12)
          }
          .layoutWeight(1)
          if (this.side === Quality.High) {
            this.indicator()
          }
        }
        .width('100%').height('100%').padding({ left: 13, right: 13 })
      }
      .width('100%').height('100%')
      .scale({ x: this.held ? 0.91 : 1, y: this.held ? 0.91 : 1 })
      .animation(this.held ? ease(this.reduced, 90) : spring(this.reduced, 0.38, 0.50))
    }
    .width('100%').height(76).padding(0)
    .borderRadius(23).backgroundColor($r('app.color.surface'))
    .scale({ x: this.zoom(), y: this.zoom() })
    .translate({ y: this.reduced ? 0 : -this.strength() * (4 + this.emphasis * 5) })
    .opacity(1 + Math.min(0, this.side * this.affinity) * 0.5)
    .enabled(this.active)
    .accessibilityText(label(this.phase, this.side) + '，' + subtitle(this.phase, this.side))
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) this.held = true;
      if (event.type === TouchType.Cancel || event.type === TouchType.Up) this.held = false;
    })
    .onClick(() => this.select(this.side))
  }
}
