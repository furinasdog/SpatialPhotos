import type { SpatialPlane } from 'libspatial.so';
import { Photo, clamp } from '../model/Photo';
import { cover } from '../services/Images';
import { MotionDriver } from '../services/MotionDriver';
import { ease } from './Actions';
import { ContinuousPhoto } from './ContinuousPhoto';

@Component
export struct PhotoStage {
  @StorageProp('reduceMotion') reduced: boolean = false;
  @Require @Prop photo: Photo;
  driver?: MotionDriver;
  @Link layers: SpatialPlane[];
  @Prop cameraX: number = 0;
  @Prop cameraY: number = 0;
  @Prop power: number = 0;
  @Prop original: boolean = false;
  @Prop cropRatio: number = 0;
  @Prop fill: boolean = true;
  @Link panX: number;
  @Link panY: number;
  tap: () => void = () => {};
  @State private availableWidth: number = 1;
  @State private availableHeight: number = 1;
  private initialX: number = 0;
  private initialY: number = 0;

  private aspect(): number {
    return this.photo.width / this.photo.height;
  }

  private frameW(): number {
    if (this.cropRatio > 0) return Math.min(this.availableWidth, this.availableHeight * this.cropRatio);
    return this.fill ? this.availableWidth : Math.min(this.availableWidth, this.availableHeight * this.aspect());
  }

  private frameH(): number {
    if (this.cropRatio > 0) return this.frameW() / this.cropRatio;
    return this.fill ? this.availableHeight : this.frameW() / this.aspect();
  }

  private imageW(): number {
    return Math.max(this.frameW(), this.frameH() * this.aspect());
  }

  private imageH(): number {
    return this.imageW() / this.aspect();
  }

  private travel(): number {
    return Math.min(this.imageW(), this.imageH()) * this.power / 100;
  }

  private dragRange(): number {
    return Math.max(68, Math.min(174, Math.min(this.frameW(), this.frameH()) * 0.50));
  }

  private drag(event: GestureEvent): void {
    if (this.cropRatio > 0) {
      const dx = this.imageW() - this.frameW();
      const dy = this.imageH() - this.frameH();
      if (dx > 1) this.panX = clamp(this.initialX - event.offsetX / dx, 0, 1);
      if (dy > 1) this.panY = clamp(this.initialY - event.offsetY / dy, 0, 1);
    } else if (!this.original) {
      this.driver?.drag(event.offsetX, event.offsetY, this.dragRange());
    }
  }

  build() {
    Stack() {
      if (!this.fill && this.cropRatio === 0) {
        Image(cover(this.photo))
          .width('100%').height('100%').objectFit(ImageFit.Cover)
          .blur(44).scale({ x: 1.22, y: 1.22 }).opacity(0.60)
          .draggable(false).accessibilityLevel('no')
          .transition(TransitionEffect.opacity(0).animation(ease(this.reduced)))
      }
      Stack({ alignContent: Alignment.TopStart }) {
        Stack({ alignContent: Alignment.TopStart }) {
          Image(cover(this.photo, true))
            .objectFit(ImageFit.Fill)
            .width('100%').height('100%')
            .interpolation(ImageInterpolation.Medium)
          if (this.layers.length > 0) {
            Stack({ alignContent: Alignment.TopStart }) {
              ForEach(this.layers, (plane: SpatialPlane) => {
                if (plane.mesh) {
                  ContinuousPhoto({ plane: plane, horizontal: this.cameraX * this.power / 100,
                    vertical: this.cameraY * this.power * 0.0076 })
                } else {
                  Image(plane.map)
                  .width(this.imageW() * plane.width).height(this.imageH() * plane.height)
                  .position({ x: this.imageW() * plane.left, y: this.imageH() * plane.top })
                  .objectFit(ImageFit.Fill)
                  .interpolation(ImageInterpolation.Medium)
                  .draggable(false)
                  .translate({ x: this.cameraX * this.travel() * plane.shift,
                    y: this.cameraY * this.travel() * plane.shift * 0.76 })
                }
              }, (plane: SpatialPlane) => this.photo.id + '-' + plane.shift)
            }
            .width('100%').height('100%')
            .scale({ x: 1 + 0.00086 * this.power, y: 1 + 0.00086 * this.power })
            .opacity(this.original ? 0 : 1)
            .animation(ease(this.reduced, 160))
            .transition(TransitionEffect.opacity(0).animation(ease(this.reduced)))
          }
        }
        .width(this.imageW()).height(this.imageH())
        .position({ x: (this.frameW() - this.imageW()) * this.panX,
          y: (this.frameH() - this.imageH()) * this.panY })
        .clip(true)
      }
      .width(this.frameW()).height(this.frameH())
      .borderRadius(this.cropRatio > 0 ? 22 : 0).clip(true)
      .accessibilityGroup(true)
      .accessibilityText(this.cropRatio > 0 ? '壁纸取景框，拖动调整位置' : this.photo.title + '，拖动查看，轻点切换工具栏')
    }
    .width('100%').height('100%').clip(true)
    .onAreaChange((_old: Area, a: Area) => {
      this.availableWidth = Math.max(1, Number(a.width));
      this.availableHeight = Math.max(1, Number(a.height));
    })
    .gesture(GestureGroup(GestureMode.Exclusive,
      PanGesture({ distance: 3 })
        .onActionStart(() => {
          this.initialX = this.panX;
          this.initialY = this.panY;
          if (this.cropRatio === 0 && !this.original) this.driver?.startDrag();
        })
        .onActionUpdate((event: GestureEvent) => this.drag(event))
        .onActionEnd((event: GestureEvent) => this.driver?.endDrag(event.velocityX, event.velocityY, this.dragRange()))
        .onActionCancel(() => this.driver?.endDrag(0, 0, this.dragRange())),
      TapGesture().onAction(() => this.tap())
    ))
  }
}
