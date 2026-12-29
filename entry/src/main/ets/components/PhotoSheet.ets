import { drawing, common2D } from '@kit.ArkGraphics2D';
import { image } from '@kit.ImageKit';
import { CardPose, surfaceChanged } from '../model/ComposerMotion';
import { Ripple, Ripples, REVEAL_SECONDS, smoothStep } from '../model/Ripples';

export const GUTTER = 3;
const CREST_STOPS: number[] = [0, 0.07, 0.24, 0.39, 0.485, 0.53, 0.64, 0.79, 1];
const CREST_COLORS: number[] = [0x000d2b52, 0x04062450, 0x52112d52, 0x1b0a1e3f, 0x40b2e6ff,
  0xaaf5feff, 0x45a2e1ff, 0x19042a51, 0x000b2352];
const GLINT_COLORS: number[] = [0x00ffffff, 0x38ffffff, 0x00ffffff];

// The card is one transparent surface. Clip the image and stroke the contour in
// the same physical coordinates. The extra gutter survives perspective sampling.
export class PhotoSheet extends DrawModifier {
  private readonly brush = new drawing.Brush();
  private readonly pen = new drawing.Pen();
  private readonly sampling = new drawing.SamplingOptions(drawing.FilterMode.FILTER_MODE_LINEAR);
  private readonly waves = new Ripples();
  private frame: CardPose = new CardPose();
  private current?: image.PixelMap;
  private previous?: image.PixelMap;
  private density: number = 1;
  private ratio: number = 1;
  private corner: number = 0;
  private idle: number = 0x66ffffff;
  private left: number = 0xff235fcc;
  private right: number = 0xff7044b4;
  private readonly crestColors: number[] = [];
  private readonly crestPositions: number[] = [];
  private clip?: drawing.RoundRect;
  private contour?: drawing.RoundRect;
  private clipWidth: number = 0;
  private clipHeight: number = 0;
  private clipRadius: number = 0;
  private contourWidth: number = 0;
  private elapsed: number = 0;
  private reveal: number = 0;
  private water: boolean = false;
  private dots: boolean = false;
  private readonly dotGroups: common2D.Point[][] = [[], [], [], [], [], []];
  private readonly dotsPool: common2D.Point[] = [];
  private readonly dotPen = new drawing.Pen();
  private reduced: boolean = false;

  configure(density: number, idle: number, left: number, right: number): void {
    this.density = density;
    this.idle = idle;
    this.left = left;
    this.right = right;
    this.pen.setAntiAlias(true);
    this.dotPen.setAntiAlias(true);
    this.dotPen.setCapStyle(drawing.CapStyle.ROUND_CAP);
    this.brush.setAntiAlias(true);
  }

  // The drawing owns all PixelMaps until they are replaced or the page closes.
  show(map: image.PixelMap, ratio: number, reveal: boolean): void {
    if (this.previous) this.previous.release().catch(() => {});
    this.previous = this.current;
    this.current = map;
    this.ratio = ratio;
    this.reveal = reveal && !this.reduced && this.previous ? 0.00001 : 0;
    if (this.reveal === 0) this.retire();
    this.invalidate();
  }

  private retire(): void {
    this.previous?.release().catch(() => {});
    this.previous = undefined;
    this.reveal = 0;
  }

  dispose(): void {
    this.retire();
    this.current?.release().catch(() => {});
    this.current = undefined;
  }

  animate(pose: CardPose, corner: number, reduced: boolean, water: boolean, dots: boolean, seconds: number): void {
    // All transforms and the refraction advance on the same display timestamp.
    // Keep the surface cached while only transforms or sub-alpha changes occur.
    const radius = corner * this.density;
    if (!water && !this.water && !this.reveal && reduced === this.reduced && this.corner === radius &&
      !surfaceChanged(this.frame, pose)) return;
    this.dots = dots;
    this.frame = pose;
    this.corner = radius;
    this.reduced = reduced;
    const dt = Number.isFinite(seconds) ? Math.max(0, Math.min(0.070, seconds)) : 0;
    if (!this.water && water) this.elapsed = 0;
    this.water = water && !reduced;
    if (this.water) this.elapsed += dt;
    if (this.reveal > 0) {
      this.reveal += dt / REVEAL_SECONDS;
      if (this.reveal >= 1 || reduced) this.retire();
    }
    this.invalidate();
  }

  private photo(canvas: drawing.Canvas, map: image.PixelMap, w: number, h: number, warp: boolean): void {
    canvas.attachBrush(this.brush);
    if (warp) {
      canvas.drawPixelMapMesh(map, this.waves.side, this.waves.side, this.waves.points, 0, null, 0);
    } else {
      const extraX = Math.max(0, h * this.ratio - w) * 0.5;
      const extraY = Math.max(0, w / this.ratio - h) * 0.5;
      canvas.drawImageRect(map, { left: -extraX, top: -extraY, right: w + extraX, bottom: h + extraY }, this.sampling);
    }
    canvas.detachBrush();
  }

  private crest(canvas: drawing.Canvas, x: number, y: number, wave: Ripple, large: boolean): void {
    if (wave.weight < 0.002 || wave.radius < 1) return;
    const range = wave.radius + wave.width;
    // A trough, refracted highlight and secondary reflection follow the displaced
    // texels. The softly shaded sides give the wave depth even on a flat sky.
    const shaderColors = this.crestColors;
    const positions = this.crestPositions;
    shaderColors.length = positions.length = 0;
    for (let i = 0; i < CREST_STOPS.length; ++i) {
      const t = (wave.radius + wave.width * (CREST_STOPS[i] * 2 - 1)) / range;
      if (t < 0) continue;
      shaderColors.push(CREST_COLORS[i]);
      positions.push(Math.min(1, t));
    }
    const shader = drawing.ShaderEffect.createRadialGradient({ x: x, y: y }, range,
      shaderColors, drawing.TileMode.CLAMP, positions);
    this.brush.setShaderEffect(shader);
    this.brush.setAlpha(Math.round((large ? 244 : 186) * wave.weight));
    canvas.attachBrush(this.brush);
    canvas.drawCircle(x, y, range);
    canvas.detachBrush();
    this.brush.setShaderEffect(null);
    this.brush.setAlpha(255);
    this.pen.setColor(Math.round((large ? 130 : 60) * wave.weight), 235, 254, 255);
    this.pen.setStrokeWidth(this.density * (large ? 1.55 : 0.68));
    canvas.attachPen(this.pen);
    canvas.drawCircle(x, y, wave.radius + wave.width * 0.057);
    canvas.detachPen();
  }

  // Group the illuminated points by intensity: six draw calls, not one per dot.
  private matrix(canvas: drawing.Canvas, w: number, h: number): void {
    const d = this.density;
    const stride = Math.max(9.6 * d, Math.sqrt(w * h / 1250));
    const nx = Math.floor(w / stride);
    const ny = Math.floor(h / stride);
    const strength = this.frame.progress * smoothStep(this.elapsed / 0.4);
    this.brush.setColor(Math.round(48 * strength), 9, 27, 54);
    canvas.attachBrush(this.brush);
    canvas.drawRect({ left: 0, top: 0, right: w, bottom: h });
    canvas.detachBrush();
    for (const group of this.dotGroups) group.length = 0;
    while (this.dotsPool.length < nx * ny) this.dotsPool.push({ x: 0, y: 0 });
    let index = 0;
    const time = this.elapsed * 2.68;
    for (let i = 0; i < ny; ++i) {
      const y = (i - (ny - 1) * 0.5) * stride;
      const phase = 0.176 * i - time + 0.82 * Math.cos(i * 0.42 - time);
      for (let j = 0; j < nx; ++j) {
        const x = (j - (nx - 1) * 0.5) * stride;
        const wave = (0.5 + 0.5 * Math.cos(0.206 * j + phase));
        const p = wave * wave * wave;
        const k = Math.min(5, Math.floor(5.8 * p));
        const dot = this.dotsPool[index++];
        dot.x = w / 2 + x;
        dot.y = h / 2 + y - stride * 0.34 * p;
        this.dotGroups[k].push(dot);
      }
    }
    // Avoid one native path construction per point on every frame.
    for (let i = 0; i < this.dotGroups.length; ++i) {
      if (this.dotGroups[i].length === 0) continue;
      this.dotPen.setColor(Math.round((65 + i * 36) * strength), 187 + 12 * i, 228 + 5 * i, 255);
      this.dotPen.setStrokeWidth(2 * d * (0.65 + 0.35 * i));
      canvas.attachPen(this.dotPen);
      canvas.drawPoints(this.dotGroups[i]);
      canvas.detachPen();
    }
    this.brush.setColor(255, 255, 255, 255);
  }

  private light(canvas: drawing.Canvas, w: number, h: number): void {
    const shine = this.frame.light;
    if (this.reduced || Math.abs(shine) < 0.02) return;
    const x = w * (0.5 + 0.72 * shine);
    const shader = drawing.ShaderEffect.createLinearGradient({ x: x - w * 0.42, y: 0 },
      { x: x + w * 0.26, y: w * 0.22 }, GLINT_COLORS, drawing.TileMode.CLAMP);
    this.brush.setShaderEffect(shader);
    this.brush.setAlpha(Math.round(150 * Math.abs(shine)));
    canvas.attachBrush(this.brush);
    canvas.drawRect({ left: 0, top: 0, right: w, bottom: h });
    canvas.detachBrush();
    this.brush.setShaderEffect(null);
    this.brush.setAlpha(255);
  }

  private outline(canvas: drawing.Canvas, w: number, h: number): void {
    const p = this.frame;
    const alpha = (1 - p.end);
    if (alpha <= 0) return;
    const emphasis = smoothStep((Math.abs(p.direction) - 0.3) / 0.62);
    const tint = p.direction > 0 ? this.right : this.left;
    const width = Math.max(1, this.density * (0.62 + p.emphasis * 1.37));
    if (!this.contour || this.contourWidth !== width) {
      this.contourWidth = width;
      const inset = 0.32 * width;
      const r = Math.max(0, this.corner - inset);
      this.contour = new drawing.RoundRect({ left: inset, top: inset, right: w - inset, bottom: h - inset }, r, r);
    }
    const shape = this.contour;
    for (let i = 0; i < 2; ++i) {
      const c = i === 0 ? this.idle : tint;
      const opacity = alpha * (i === 0 ? 1 - emphasis : emphasis);
      if (opacity < 0.002) continue;
      this.pen.setColor(Math.round((c >>> 24) * opacity), (c >>> 16) & 255, (c >>> 8) & 255, c & 255);
      this.pen.setStrokeWidth(width);
      canvas.attachPen(this.pen);
      canvas.drawRoundRect(shape);
      canvas.detachPen();
    }
  }

  drawContent(context: DrawContext): void {
    if (!this.current) return;
    const g = GUTTER * this.density;
    const w = context.sizeInPixel.width - 2 * g;
    const h = context.sizeInPixel.height - 2 * g;
    if (w <= 1 || h <= 1) return;
    const canvas = context.canvas;
    canvas.save();
    canvas.translate(g, g);
    canvas.save();
    if (!this.clip || w !== this.clipWidth || h !== this.clipHeight || this.corner !== this.clipRadius) {
      this.clipWidth = w;
      this.clipHeight = h;
      this.clipRadius = this.corner;
      this.contour = undefined;
      this.clip = new drawing.RoundRect({ left: 0, top: 0, right: w, bottom: h }, this.corner, this.corner);
    }
    canvas.clipRoundRect(this.clip, drawing.ClipOp.INTERSECT, true);
    const warp = ((this.water && !this.dots) || this.reveal > 0) && this.frame.end < 0.001;
    if (warp) this.waves.update(w, h, this.elapsed, this.water ? this.frame.progress : 0, this.reveal);
    if (this.previous && warp) {
      this.photo(canvas, this.previous, w, h, true);
      canvas.save();
      const path = new drawing.Path();
      path.addCircle(w / 2, h / 2, Math.max(0.1, this.waves.front.radius));
      canvas.clipPath(path, drawing.ClipOp.INTERSECT, true);
      this.photo(canvas, this.current, w, h, true);
      canvas.restore();
    } else {
      this.photo(canvas, this.current, w, h, warp);
    }
    if (warp) {
      this.crest(canvas, w / 2, h / 2, this.waves.first, false);
      this.crest(canvas, w / 2, h / 2, this.waves.second, false);
      this.crest(canvas, w / 2, h / 2, this.waves.front, true);
    }
    if (this.dots && this.water && !warp) this.matrix(canvas, w, h);
    this.light(canvas, w, h);
    canvas.restore();
    this.outline(canvas, w, h);
    canvas.restore();
  }
}
