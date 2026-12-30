import { util } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { Action, Tone, reveal, spring } from './Actions';

const LICENSES: string[] = [
  'GPL-3.0-or-later', 'Apache-2.0', 'CC-BY-SA-4.0', 'ncnn', 'glslang', 'Real-ESRGAN', 'Real-ESRGAN-ncnn-vulkan', 'IsACG'
];

@Component
export struct About {
  @StorageProp('windowInsets') private insets: Padding = { top: 0, bottom: 0 };
  @StorageProp('reduceMotion') reduced: boolean = false;
  close: () => void = () => {};
  restore: () => void = () => {};
  @State private showLicenses: boolean = false;
  @State private selected: string = '';
  @State private licenseText: string = '';
  private request: number = 0;

  @Builder
  private section(title: string, detail: string) {
    Column({ space: 8 }) {
      Text(title).fontWeight(FontWeight.Medium).fontSize(18).fontColor($r('app.color.ink'))
      Text(detail).fontSize(15).lineHeight(24).fontColor($r('app.color.muted')).copyOption(CopyOptions.LocalDevice)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }

  aboutToDisappear(): void {
    this.request++;
  }

  private async readLicense(name: string): Promise<void> {
    const id = ++this.request;
    this.selected = name === this.selected ? '' : name;
    this.licenseText = '';
    if (!this.selected) return;
    const ctx = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      const data = await ctx.resourceManager.getRawFileContent('licenses/' + name + '.txt');
      if (id === this.request) this.licenseText = util.TextDecoder.create('utf-8').decodeToString(data);
    } catch {
      if (id === this.request) this.licenseText = '暂时无法读取许可文件';
    }
  }

  @Builder
  private licenseList() {
    Column() {
      ForEach(LICENSES, (name: string) => {
        Row({ space: 6 }) {
          Text(name).fontSize(14).fontColor($r('app.color.ink')).layoutWeight(1)
          SymbolGlyph($r('sys.symbol.chevron_right')).fontSize(14).fontColor([$r('app.color.muted')])
            .rotate({ angle: this.selected === name ? 90 : 0 }).animation(spring(this.reduced))
        }
        .width('100%').padding({ left: 15, right: 15 }).height(48)
        .onClick(() => this.readLicense(name))
        .accessibilityText((this.selected === name ? '收起' : '展开') + name)
        if (this.selected === name && this.licenseText) {
          Text(this.licenseText).fontColor($r('app.color.muted')).fontSize(13).lineHeight(20)
            .copyOption(CopyOptions.LocalDevice).width('100%').padding({ left: 15, right: 15, bottom: 14 })
        }
      }, (name: string) => name)
    }.width('100%').backgroundColor($r('app.color.raised')).borderRadius(20)
  }

  build() {
    Column() {
      Row() {
        Action({ icon: $r('sys.symbol.chevron_backward'), hint: '返回设置', action: this.close })
        Text('关于空间照片').fontSize(21).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
      }.width('100%').padding({ top: 8, bottom: 12, left: 8 })
      Scroll() {
        Column({ space: 26 }) {
          this.section('照片与隐私', '无需账号，所有 AI 模型随应用安装。照片在本机处理，应用不会上传照片。分享时，你选择的接收方可能获得带有位置等元数据的原图。移出照片墙只会删除应用内的副本。')
          this.section('生成与超分', '选图后左滑快速生成，右滑高精生成。需要超分时，先放大再计算景深。默认仅在照片短边小于屏幕宽度时询问。批量导入只选一次，超分只应用到符合条件的照片。')
          this.section('处理队列', '可以随时停止并保留已完成的照片。切到后台后，系统允许时会短时继续，暂停后回到应用即可恢复。重新启动时，可从照片墙继续已暂存的任务。')
          this.section('空间预览', '倾斜设备或拖动照片查看景深。轻点照片可隐藏工具。点「回正」将当前姿势设为中心。在照片墙长按照片，可快速打开操作菜单。')
          this.section('分享与保存', '普通分享包含原图和一段短片。动态照片将静态图和视频组合成一个图库资源。空间照片文件包含原图、景深、背景、预览短片和视差参数。')
          this.section('系统壁纸', '在预览中选择「用作壁纸」，调整画面并保存，再从图库的「更多」中设为壁纸。系统使用静态图片。短片保留视差运动，跟随倾斜的效果在应用内预览。')
          this.section('示例照片', '水下仰望 · michin_acuarium，jarsoca99\n山间湖光 · Derwentwater，mendhak\n两图来自 Ubuntu 壁纸，已缩放并生成景深，沿用 CC BY-SA 4.0。\nhttps://creativecommons.org/licenses/by-sa/4.0/\n\n悉尼港湾 · Depth Anything 3，SOH/000.png，已缩放并生成景深，Apache-2.0。')
          Action({ label: '恢复示例照片', textOnly: true, tone: Tone.Secondary, span: 148, action: this.restore })
          this.section('源代码', 'SpatialPhotos 自研代码采用 GNU GPL 第 3 版或更新版本。\nhttps://github.com/furinasdog/SpatialPhotos')
          this.section('开源组件', '快速 · Depth Anything V2 Small · Apache-2.0\n模型转换 · FeiGeChuanShu\n高精 · Depth Anything 3 Base · Apache-2.0\nLaMa-Dilated · Apache-2.0\nONNX 导出 · baby2008\n风格识别 · IsACG v2 · MoYan · MIT\n超分 · Real-ESRGAN · BSD 3-Clause\nReal-ESRGAN-ncnn-vulkan · MIT\nncnn · Tencent，BSD 3-Clause\nglslang · Khronos Group 等')
          Action({ label: this.showLicenses ? '收起许可' : '查看许可', textOnly: true, tone: Tone.Secondary,
            span: 124, action: () => {
              this.showLicenses = !this.showLicenses;
              this.readLicense('');
            } })
          if (this.showLicenses) {
            this.licenseList()
          }
        }.width('100%').constraintSize({ maxWidth: 670 }).alignItems(HorizontalAlign.Start)
        .padding({ left: 22, right: 22, top: 10, bottom: 36 })
      }.layoutWeight(1).width('100%').scrollBar(BarState.Auto)
    }.width('100%').height('100%').padding(this.insets).backgroundColor($r('app.color.canvas')).transition(reveal(this.reduced))
  }
}
