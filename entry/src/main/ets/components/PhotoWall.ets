import { Photo, PhotoAction } from '../model/Photo';
import { cover } from '../services/Images';
import { Action, spring, Tone, ease } from './Actions';

class PhotoRow {
  public items: Photo[];
  public featured: boolean;
  public columns: number;

  constructor(items: Photo[], featured: boolean, columns: number) {
    this.items = items;
    this.featured = featured;
    this.columns = columns;
  }

  key(): string {
    return (this.featured ? 'f' : 't') + this.columns + '-' + this.items.map((item: Photo) => item.id).join('-');
  }
}

class Rows implements IDataSource {
  private listeners: DataChangeListener[] = [];
  private rows: PhotoRow[] = [];

  arrange(items: Photo[], columns: number, featured: boolean): void {
    const rows: PhotoRow[] = [];
    if (featured && items.length > 0) rows.push(new PhotoRow([items[0]], true, columns));
    for (let i = rows.length; i < items.length; i += columns) {
      rows.push(new PhotoRow(items.slice(i, i + columns), false, columns));
    }
    this.rows = rows;
    this.listeners.forEach((listener: DataChangeListener) => listener.onDataReloaded());
  }

  totalCount(): number { return this.rows.length; }
  getData(index: number): PhotoRow { return this.rows[index]; }
  registerDataChangeListener(listener: DataChangeListener): void {
    if (!this.listeners.includes(listener)) this.listeners.push(listener);
  }
  unregisterDataChangeListener(listener: DataChangeListener): void {
    const index = this.listeners.indexOf(listener);
    if (index >= 0) this.listeners.splice(index, 1);
  }
}

@Component
struct Tile {
  @StorageProp('reduceMotion') reduced: boolean = false;
  @Require @Prop photo: Photo;
  featured: boolean = false;
  fresh: boolean = false;
  open: (photo: Photo, action: PhotoAction) => void = () => {};
  @State private pressed: boolean = false;
  @State private raised: boolean = false;
  private enterTimer: number = -1;

  private held: boolean = false;

  aboutToAppear(): void {
    this.raised = this.reduced || !this.fresh;
    if (!this.raised) this.enterTimer = setTimeout(() => this.raised = true, 25);
  }

  aboutToDisappear(): void {
    clearTimeout(this.enterTimer);
  }

  build() {
    Button({ type: ButtonType.Normal, stateEffect: false }) {
      Stack({ alignContent: Alignment.BottomStart }) {
        Image(cover(this.photo, this.featured))
          .objectFit(ImageFit.Cover).width('100%').height('100%').autoResize(true)
          .interpolation(ImageInterpolation.Medium)
        if (this.photo.sample || this.photo.detailed || this.photo.multiplier > 1) {
          Text(this.photo.sample ? '示例' : (this.photo.multiplier > 1 ?
            (this.photo.detailed ? '高精 · 超分' : '超分') : '高精')).fontSize(11).fontWeight(FontWeight.Medium).fontColor(Color.White)
            .padding({ left: 7, right: 7, top: 3, bottom: 3 }).borderRadius(6)
            .backgroundColor('#73000000').margin(9)
        }
      }
      .height('100%').width('100%')
    }
    .width('100%')
    .aspectRatio(this.featured ? Math.min(1.84, Math.max(1.04, this.photo.width / this.photo.height)) : 1)
    .padding(0).borderRadius(this.featured ? 18 : 12).clip(true).renderGroup(true)
    .backgroundColor($r('app.color.surface'))
    .accessibilityText((this.photo.sample ? '示例，' : '') + this.photo.title + '，打开空间预览')
    .scale({ x: this.pressed ? 0.953 : (this.raised ? 1 : 0.84), y: this.pressed ? 0.953 : (this.raised ? 1 : 0.84) })
    .translate({ y: this.raised ? 0 : 24 })
    .animation(this.pressed ? ease(this.reduced, 100) : spring(this.reduced, 0.47, 0.61))
    .onTouch((e: TouchEvent) => {
      if (e.type === TouchType.Down) {
        this.held = false;
        this.pressed = true;
      }
      if (e.type === TouchType.Up || e.type === TouchType.Cancel) this.pressed = false;
    })
    .parallelGesture(LongPressGesture({ duration: 420, repeat: false })
      .onAction(() => {
        this.held = true;
        this.pressed = false;
        this.open(this.photo, PhotoAction.Menu);
      }))
    .onClick(() => {
      if (!this.held) this.open(this.photo, PhotoAction.Open);
    })
  }
}

@Component
export struct PhotoWall {
  @StorageProp('windowInsets') private insets: Padding = { top: 0, bottom: 0 };
  @StorageProp('reduceMotion') reduced: boolean = false;
  @Prop @Watch('arrange') photos: Photo[] = [];
  @Prop @Watch('arrange') compact: boolean = false;
  @Prop fresh: string = '';
  @Prop ready: boolean = false;
  @Prop picking: boolean = false;
  @Prop failed: boolean = false;
  open: (photo: Photo, action: PhotoAction) => void = () => {};
  @Prop queued: number = 0;
  add: (batch: boolean) => void = () => {};
  resume: () => void = () => {};
  discard: () => void = () => {};
  density: () => void = () => {};
  tools: () => void = () => {};
  settings: () => void = () => {};
  retry: () => void = () => {};
  private readonly rows: Rows = new Rows();
  private readonly scroller: Scroller = new Scroller();
  @State private columns: number = 2;
  private lastHead: string = '';

  private arrange(): void {
    const top = this.photos.length > 0 ? this.photos[0].id : '';
    const count = this.compact ? this.columns + 1 : this.columns;
    this.rows.arrange(this.photos, count, !this.compact);
    if (top !== this.lastHead && this.lastHead.length > 0) {
      this.scroller.scrollEdge(Edge.Top);
    }
    this.lastHead = top;
  }

  aboutToAppear(): void {
    this.arrange();
  }

  build() {
    Column() {
      Row({ space: 4 }) {
        Text('空间照片').fontSize(28).fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.ink')).layoutWeight(1).maxLines(1).minFontSize(21).maxFontSize(28)
        Action({ icon: $r('sys.symbol.wand_and_stars'), hint: '小工具箱', action: this.tools })
        Action({ icon: this.compact ? $r('sys.symbol.rectangle_grid_2x1') : $r('sys.symbol.square_grid_2x2'),
          angle: this.compact ? 90 : 0, hint: this.compact ? '大图排列' : '紧凑排列', action: this.density })
        Action({ icon: $r('sys.symbol.gearshape'), hint: '设置', action: this.settings })
      }
      .width('100%').padding({ left: 20, right: 10, top: 10, bottom: 12 })
      Stack({ alignContent: Alignment.Bottom }) {
        if (!this.ready) {
          Column() {
            LoadingProgress().width(36).height(36).color($r('app.color.primary'))
          }.width('100%').height('100%').justifyContent(FlexAlign.Center)
        } else if (this.photos.length === 0) {
          Column({ space: 12 }) {
            SymbolGlyph($r('sys.symbol.square_stack_3d')).fontSize(52).fontColor([$r('app.color.muted')])
            Text(this.failed ? '无法读取照片墙' : '添加第一张空间照片')
              .fontSize(18).fontWeight(FontWeight.Medium).fontColor($r('app.color.ink'))
            if (this.failed) {
              Action({ label: '重试', textOnly: true, tone: Tone.Secondary, span: 96, action: this.retry })
            }
          }.width('100%').height('100%').padding({ bottom: 80 }).justifyContent(FlexAlign.Center)
        } else {
          List({ space: 8, scroller: this.scroller }) {
            LazyForEach(this.rows, (row: PhotoRow) => {
              ListItem() {
                Row({ space: 8 }) {
                  ForEach(row.items, (item: Photo) => {
                    Tile({ photo: item, featured: row.featured, fresh: item.id === this.fresh,
                      open: this.open }).layoutWeight(1)
                  }, (item: Photo) => item.id)
                  if (!row.featured && row.items.length < row.columns) {
                    ForEach(new Array<number>(row.columns - row.items.length).fill(0),
                      (slot: number, index: number) => {
                        Blank().layoutWeight(1)
                      }, (slot: number, index: number) => 'blank' + index)
                  }
                }.width('100%')
              }
            }, (row: PhotoRow) => row.key())
          }
          .scrollBar(BarState.Off).cachedCount(2)
          .edgeEffect(EdgeEffect.Spring, { alwaysEnabled: true })
          .contentEndOffset(100)
          .padding({ left: 12, right: 12 }).width('100%').height('100%')
        }
        Row({ space: 5 }) {
          if (this.queued > 0) {
            Action({ label: '继续处理 ' + this.queued + ' 张', icon: $r('sys.symbol.play_fill'),
              tone: Tone.Primary, tall: 54, span: 180, action: this.resume })
            Action({ hint: '放弃待处理照片', icon: $r('sys.symbol.xmark'), tone: Tone.Secondary,
              span: 46, tall: 46, action: this.discard })
          } else {
            Action({ label: this.picking ? '选择照片' : '添加照片', icon: $r('sys.symbol.plus'),
              tone: Tone.Primary, span: 155, tall: 54, waiting: this.picking,
              blocked: !this.ready || this.failed, action: () => this.add(false) })
            Action({ hint: '批量添加照片', icon: $r('sys.symbol.square_stack_3d'), tone: Tone.Secondary,
              span: 46, tall: 46, blocked: !this.ready || this.failed || this.picking, action: () => this.add(true) })
          }
        }
        .padding({ left: 4, right: 7, top: 4, bottom: 4 })
        .backgroundColor($r('app.color.canvas')).borderRadius(33)
        .shadow({ radius: 16, color: $r('app.color.card_shadow'), offsetY: 5 })
        .margin({ bottom: 13 })
      }
      .width('100%').layoutWeight(1)
    }
    .width('100%').height('100%').padding(this.insets).backgroundColor($r('app.color.canvas'))
    .onAreaChange((_old: Area, next: Area) => {
      const w = Number(next.width);
      const count = w >= 940 ? 4 : (w >= 610 ? 3 : 2);
      if (this.columns !== count) {
        this.columns = count;
        this.arrange();
      }
    })
  }
}
