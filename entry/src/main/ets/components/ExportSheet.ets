import { ExportType } from '../services/Export';
import { Action, Tone, reveal } from './Actions';

@Component
export struct ExportSheet {
  @StorageProp('windowInsets') private insets: Padding = { top: 0, bottom: 0 };
  @StorageProp('reduceMotion') reduced: boolean = false;
  @Prop sharing: boolean = false;
  @Prop enhanced: boolean = false;
  @Prop disabled: boolean = false;
  @Prop originalAvailable: boolean = true;
  select: (item: ExportType) => void = () => {};
  close: () => void = () => {};

  @Builder
  private item(type: ExportType, icon: Resource, title: string, detail: string, needsMotion: boolean) {
    Button({ type: ButtonType.Normal }) {
      Row({ space: 15 }) {
        SymbolGlyph(icon).fontSize(23).fontColor([$r('app.color.primary')]).width(27)
        Column({ space: 3 }) {
          Text(title).fontSize(16).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
          Text(detail).fontSize(12).lineHeight(17).fontColor($r('app.color.muted')).textAlign(TextAlign.Start)
        }.alignItems(HorizontalAlign.Start).layoutWeight(1)
        SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(13).fontColor([$r('app.color.muted')])
      }
      .width('100%').padding({ left: 14, right: 14, top: 13, bottom: 13 })
    }
    .width('100%').borderRadius(14).padding(0).backgroundColor(Color.Transparent)
    .opacity(needsMotion && this.disabled ? 0.48 : 1).enabled(!needsMotion || !this.disabled)
    .onClick(() => this.select(type))
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column().width('100%').height('100%').backgroundColor($r('app.color.scrim'))
        .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM]).onClick(this.close)
      Column() {
        Row() {
          Text(this.sharing ? '分享' : '保存').fontSize(22).fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.ink')).layoutWeight(1)
          Action({ hint: '关闭', icon: $r('sys.symbol.xmark'), action: this.close })
        }.width('100%').padding({ left: 14, right: 2, bottom: 7 })
        Scroll() {
          Column() {
            if (this.sharing) {
              this.item(ExportType.Pair, $r('sys.symbol.picture_on_square'), '普通分享',
                this.originalAvailable ? '原图和 4 秒 MP4 一起分享' : '已保存的照片和 4 秒 MP4 一起分享', true)
            } else {
              this.item(ExportType.Frame, $r('sys.symbol.picture'), '当前画面', '保存这一刻的视差角度', false)
              if (this.enhanced) {
                this.item(ExportType.Enhanced, $r('sys.symbol.wand_and_stars'), '超分图片', '保留放大后的分辨率', false)
              }
              this.item(ExportType.Video, $r('sys.symbol.film'), '导出视频', '4 秒循环视差 · MP4', true)
            }
            this.item(this.sharing ? ExportType.ShareMoving : ExportType.Moving, $r('sys.symbol.livephoto'), '动态照片',
              this.sharing ? '先保存到图库，再通过系统面板分享' : '在图库中将照片和视频保存为一项', true)
            this.item(this.sharing ? ExportType.ShareArchive : ExportType.Archive, $r('sys.symbol.square_stack_3d'),
              '空间照片', '图像、景深、补全背景和视频 · .spatialphoto', true)
            if (this.disabled) {
              Text('查看空间效果并调高视差后，可导出动态内容。')
                .fontSize(13).fontColor($r('app.color.muted')).padding({ top: 10, bottom: 8 })
            } else if (this.sharing) {
              Text('原图可能含有拍摄地点。动态效果取决于接收应用。')
                .fontSize(12).fontColor($r('app.color.muted')).padding({ top: 10, bottom: 8, left: 14, right: 14 })
            }
          }.width('100%')
        }.constraintSize({ maxHeight: '80%' }).scrollBar(BarState.Off)
      }
      .width('100%').constraintSize({ maxWidth: 540 }).padding({ top: 12, bottom: 20 + Number(this.insets.bottom ?? 0), left: 12, right: 12 })
      .backgroundColor($r('app.color.raised')).borderRadius({ topLeft: 28, topRight: 28 })
      .transition(reveal(this.reduced, 78)).hitTestBehavior(HitTestMode.Default)
    }
    .width('100%').height('100%').hitTestBehavior(HitTestMode.Default)
  }
}

@Component
export struct ConfirmMoving {
  @Prop sharing: boolean = false;
  confirm: () => void = () => {};
  close: () => void = () => {};

  build() {
    Stack() {
      Column({ space: 15 }) {
        SymbolGlyph($r('sys.symbol.livephoto')).fontSize(44).fontColor([$r('app.color.primary')])
        Text('动态照片已就绪').fontSize(19).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
        Text(this.sharing ? '保存后打开系统分享面板。' : '图片和视频将作为一张动态照片保存。')
          .fontSize(14).fontColor($r('app.color.muted')).textAlign(TextAlign.Center)
        SaveButton({ icon: SaveIconStyle.FULL_FILLED, text: SaveDescription.SAVE_TO_GALLERY,
          buttonType: ButtonType.Capsule })
          .height(50).width(195).fontSize(16)
          .onClick((_event: ClickEvent, result: SaveButtonOnClickResult) => {
            if (result === SaveButtonOnClickResult.SUCCESS) this.confirm();
            else if (result === SaveButtonOnClickResult.TEMPORARY_AUTHORIZATION_FAILED) {
              this.getUIContext().getPromptAction().showToast({ message: '未获得本次保存授权，请重试' });
            }
          })
        Action({ label: '取消', span: 106, textOnly: true, tone: Tone.Plain, action: this.close })
      }
      .width('86%').constraintSize({ maxWidth: 360 }).padding(23)
      .borderRadius(24).backgroundColor($r('app.color.raised'))
    }
    .width('100%').height('100%').hitTestBehavior(HitTestMode.Default).backgroundColor($r('app.color.scrim'))
    .expandSafeArea([SafeAreaType.SYSTEM, SafeAreaType.CUTOUT], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
