import { Photo, PhotoAction } from '../model/Photo';
import { cover } from '../services/Images';
import { Action, Tone, reveal, ease, spring } from './Actions';

@Component
export struct PhotoMenu {
  @StorageProp('reduceMotion') reduced: boolean = false;
  @Require @Prop photo: Photo;
  close: () => void = () => {};
  select: (action: PhotoAction) => void = () => {};
  @State private maxWidth: number = 274;
  @State private maxHeight: number = 290;

  private fitWidth(): number {
    return Math.min(this.maxWidth, this.maxHeight * this.photo.width / this.photo.height);
  }

  private lift(): TransitionEffect {
    if (this.reduced) return TransitionEffect.opacity(0).animation({ duration: 0 });
    const enter = TransitionEffect.scale({ x: 0.78, y: 0.78 })
      .combine(TransitionEffect.translate({ y: 42 })).animation(spring(false, 0.46, 0.67))
      .combine(TransitionEffect.opacity(0).animation(ease(false, 140)));
    return TransitionEffect.asymmetric(enter, TransitionEffect.opacity(0)
      .combine(TransitionEffect.scale({ x: 0.94, y: 0.94 })).animation(ease(false, 175)));
  }

  build() {
    Stack() {
      Column().width('100%').height('100%').backgroundColor($r('app.color.scrim'))
        .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
        .onClick(this.close).transition(TransitionEffect.opacity(0).animation(ease(this.reduced, 190)))
      Column({ space: 15 }) {
        Image(cover(this.photo, true))
          .width(this.fitWidth()).aspectRatio(this.photo.width / this.photo.height).autoResize(true)
          .interpolation(ImageInterpolation.High).objectFit(ImageFit.Contain)
          .borderRadius(17).clip(true).renderGroup(true)
          .shadow({ radius: 26, color: $r('app.color.card_shadow'), offsetY: 9 })
          .onClick(() => this.select(PhotoAction.Open)).accessibilityText('预览' + this.photo.title)
          .transition(this.lift())
        Column({ space: 3 }) {
          Action({ label: '空间预览', icon: $r('sys.symbol.square_stack_3d'), span: '100%', tall: 46,
            tone: Tone.Selected, action: () => this.select(PhotoAction.Open) })
          Row({ space: 6 }) {
            Action({ label: '分享', icon: $r('sys.symbol.share'), span: '100%', tall: 45,
              action: () => this.select(PhotoAction.Share) }).layoutWeight(1)
            Action({ label: '保存', icon: $r('sys.symbol.square_and_arrow_down'), span: '100%', tall: 45,
              action: () => this.select(PhotoAction.Save) }).layoutWeight(1)
          }.width('100%')
          Divider().color($r('app.color.surface')).width('89%')
          Action({ label: '重新处理', icon: $r('sys.symbol.wand_and_stars'), span: '100%', tall: 45,
            action: () => this.select(PhotoAction.Process) })
          Action({ label: this.photo.sample ? '隐藏示例' : '移出照片墙',
            icon: this.photo.sample ? $r('sys.symbol.eye_slash') : $r('sys.symbol.trash'),
            tone: Tone.Danger, span: '100%', tall: 45, action: () => this.select(PhotoAction.Remove) })
        }.width('100%').padding(8).backgroundColor($r('app.color.raised')).borderRadius(24)
          .shadow({ radius: 20, color: $r('app.color.card_shadow'), offsetY: 6 })
          .transition(reveal(this.reduced, 46))
      }.width('77%').constraintSize({ maxWidth: 345 })
    }
    .width('100%').height('100%')
    .onAreaChange((_prev: Area, next: Area) => {
      this.maxWidth = Math.min(345, Number(next.width) * 0.77);
      this.maxHeight = Math.max(48, Math.min(420, Number(next.height) - 285));
    })
  }
}
