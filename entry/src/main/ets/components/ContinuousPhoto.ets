import { drawing } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { CameraFrames } from '../model/Motion';
import type { SpatialPlane } from 'libspatial.so';

// A single textured grid keeps the projection continuous on fine contours. Reuse
// the vertex list across display frames and let the renderer sample the PixelMap.
class SurfaceDrawing extends DrawModifier {
  private map?: image.PixelMap;
  private z: Float32Array = new Float32Array(0);
  private points: number[] = [];
  private side: number = 0;
  private x: number = 0;
  private y: number = 0;
  private brush: drawing.Brush = new drawing.Brush();

  load(plane: SpatialPlane): void {
    if (!plane.mesh) return;
    this.z = new Float32Array(plane.mesh);
    this.side = Math.floor(Math.sqrt(this.z.length));
    this.points = new Array<number>(2 * this.z.length);
    this.map = plane.map;
    this.brush.setAntiAlias(true);
  }

  view(x: number, y: number): void {
    this.x = x;
    this.y = y;
    this.invalidate();
  }

  drawContent(context: DrawContext): void {
    if (!this.map || this.side < 2) return;
    const px = context.sizeInPixel;
    const steps = this.side - 1;
    const unit = Math.min(px.width, px.height);
    const dx = unit * this.x;
    const dy = unit * this.y;
    const dw = px.width / steps;
    const dh = px.height / steps;
    let i = 0;
    for (let row = 0; row <= steps; ++row) {
      for (let column = 0; column <= steps; ++column) {
        this.points[2 * i] = column * dw + this.z[i] * dx;
        this.points[2 * i + 1] = row * dh + this.z[i] * dy;
        ++i;
      }
    }
    const canvas = context.canvas;
    canvas.attachBrush(this.brush);
    try {
      canvas.drawPixelMapMesh(this.map, steps, steps, this.points, 0, null, 0);
    } finally {
      canvas.detachBrush();
    }
  }
}

@Component
export struct ContinuousPhoto {
  @Require plane: SpatialPlane;
  @Require camera: CameraFrames;
  @Prop @Watch('powerChanged') power: number = 0;
  private readonly modifier: SurfaceDrawing = new SurfaceDrawing();

  aboutToAppear(): void {
    this.modifier.load(this.plane);
    this.camera.attach(this.updateView);
  }

  aboutToDisappear(): void {
    this.camera.detach(this.updateView);
  }

  private powerChanged(): void {
    this.updateView(this.camera.x, this.camera.y);
  }

  private readonly updateView = (x: number, y: number): void => {
    this.modifier.view(x * this.power / 100, y * this.power * 0.0076);
  };

  build() {
    Column().width('100%').height('100%').drawModifier(this.modifier)
  }
}
