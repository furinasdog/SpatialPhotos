import { curves } from '@kit.ArkUI';

export enum Tone { Plain, Secondary, Primary, Selected, Danger }

// A short, lively return for touch targets and a slower, more damped one for whole surfaces.
export function spring(reduced: boolean, response: number = 0.38, damping: number = 0.65): AnimateParam {
  if (reduced) return { duration: 0, curve: Curve.Linear };
  return { curve: curves.responsiveSpringMotion(response, damping, 0.12) };
}

export function ease(reduced: boolean, duration: number = 220): AnimateParam {
  return { duration: reduced ? 0 : duration, curve: curves.cubicBezierCurve(0.19, 0.82, 0.26, 1) };
}

export function reveal(reduced: boolean, offset: number = 32): TransitionEffect {
  if (reduced) return TransitionEffect.opacity(0).animation({ duration: 0 });
  const enter = TransitionEffect.translate({ y: offset })
    .combine(TransitionEffect.scale({ x: 0.925, y: 0.925 }))
    .animation(spring(false, 0.48, 0.71))
    .combine(TransitionEffect.opacity(0).animation(ease(false, 180)));
  const leave = TransitionEffect.translate({ y: offset * 0.7 })
    .combine(TransitionEffect.scale({ x: 0.96, y: 0.96 }))
    .combine(TransitionEffect.opacity(0)).animation(ease(false, 195));
  return TransitionEffect.asymmetric(enter, leave);
}

@Component
export struct Action {
  @StorageProp('reduceMotion') reduced: boolean = false;
  @Prop label: string = '';
  @Prop hint: string = '';
  @Prop icon: Resource = $r('sys.symbol.plus');
  @Prop textOnly: boolean = false;
  @Prop tone: Tone = Tone.Plain;
  @Prop span: Length = 44;
  @Prop tall: number = 44;
  @Prop waiting: boolean = false;
  @Prop blocked: boolean = false;
  @Prop angle: number = 0;
  action: () => void = () => {};
  @State pressed: boolean = false;

  private surfaceColor(): ResourceColor {
    if (this.tone === Tone.Primary) return $r('app.color.primary');
    if (this.tone === Tone.Selected) return $r('app.color.tint');
    if (this.tone === Tone.Secondary || this.pressed) return $r('app.color.surface');
    return Color.Transparent;
  }

  private iconColor(): ResourceColor {
    if (this.tone === Tone.Primary) return $r('app.color.on_primary');
    if (this.tone === Tone.Selected) return $r('app.color.primary');
    if (this.tone === Tone.Danger) return $r('app.color.danger');
    return $r('app.color.ink');
  }

  build() {
    Button({ type: ButtonType.Capsule, stateEffect: false }) {
      Row({ space: this.label.length > 0 ? 7 : 0 }) {
        if (this.waiting) {
          LoadingProgress().width(21).height(21).color(this.iconColor())
        } else if (!this.textOnly) {
          SymbolGlyph(this.icon)
            .fontSize(this.label.length > 0 ? 19 : 22)
            .fontWeight(FontWeight.Medium)
            .fontColor([this.iconColor()])
            .rotate({ angle: this.angle + (this.pressed && this.label.length > 0 ? -8 : 0) })
            .animation(spring(this.reduced, 0.42, 0.55))
        }
        if (this.label.length > 0) {
          Text(this.label)
            .fontSize(this.tall >= 48 ? 16 : 14).fontWeight(FontWeight.Medium)
            .fontColor(this.iconColor()).maxLines(1).minFontSize(11).maxFontSize(this.tall >= 48 ? 16 : 14)
        }
      }.justifyContent(FlexAlign.Center).alignItems(VerticalAlign.Center)
    }
    .padding({ left: this.label.length > 0 ? 8 : 0, right: this.label.length > 0 ? 8 : 0 })
    .width(this.span).height(this.tall)
    .backgroundColor(this.surfaceColor())
    .scale({ x: this.pressed ? 0.91 : 1, y: this.pressed ? 0.91 : 1 })
    .animation(this.pressed ? ease(this.reduced, 95) : spring(this.reduced, 0.38, 0.49))
    .opacity(this.blocked ? 0.48 : 1)
    .enabled(!this.blocked && !this.waiting)
    .accessibilityText(this.hint.length > 0 ? this.hint : this.label)
    .onTouch((event: TouchEvent) => {
      if (event.type === TouchType.Down) this.pressed = true;
      if (event.type === TouchType.Up || event.type === TouchType.Cancel) this.pressed = false;
    })
    .onClick(() => this.action())
  }
}
