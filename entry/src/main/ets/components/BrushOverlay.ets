import { Brush } from '../model/Brush';

@Component
export struct BrushOverlay {
  @Require brush: Brush;
  @Prop diameter: number = 8;
  @Prop @Watch('redraw') revision: number = 0;
  changed: () => void = () => {};
  private finger: number = -1;
  private readonly ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(new RenderingContextSettings(true));

  private draw(from: number): void {
    const ctx = this.ctx;
    const w = ctx.width;
    const h = ctx.height;
    ctx.lineCap = 'round';
    ctx.lineJoin = 'round';
    ctx.strokeStyle = '#5470FF';
    ctx.fillStyle = '#5470FF';
    for (let i = from; i < this.brush.length; i += 5) {
      const x = this.brush.value(i) * w;
      const y = this.brush.value(i + 1) * h;
      const endX = this.brush.value(i + 2) * w;
      const endY = this.brush.value(i + 3) * h;
      const radius = Math.min(w, h) * this.brush.value(i + 4);
      ctx.beginPath();
      if (endX === x && endY === y) {
        ctx.arc(x, y, radius, 0, Math.PI * 2);
        ctx.fill();
      } else {
        ctx.lineWidth = radius * 2;
        ctx.moveTo(x, y);
        ctx.lineTo(endX, endY);
        ctx.stroke();
      }
    }
  }

  private redraw(): void {
    if (!this.ctx.width || !this.ctx.height) return;
    this.ctx.clearRect(0, 0, this.ctx.width, this.ctx.height);
    this.draw(0);
  }

  private touch(event: TouchEvent): void {
    if (!this.ctx.width || !this.ctx.height) return;
    if (event.type === TouchType.Cancel || event.type === TouchType.Up) {
      if (event.type === TouchType.Cancel || event.changedTouches.some((p: TouchObject) => p.id === this.finger)) {
        this.brush.end();
        this.finger = -1;
      }
      return;
    }
    const start = this.brush.length;
    if (event.type === TouchType.Down && this.finger < 0 && event.changedTouches.length) {
      const p = event.changedTouches[0];
      this.finger = p.id;
      this.brush.begin(p.x / this.ctx.width, p.y / this.ctx.height, this.diameter / 200);
      this.changed();
    } else if (event.type === TouchType.Move) {
      const p = event.touches.find((point: TouchObject) => point.id === this.finger);
      if (p) this.brush.move(p.x / this.ctx.width, p.y / this.ctx.height);
    }
    this.draw(start);
    if (this.brush.full && this.finger !== -1) {
      this.getUIContext().getPromptAction().showToast({ message: '笔触已达上限，请撤销或先完成修补' });
      this.finger = -1;
    }
  }

  build() {
    Canvas(this.ctx).width('100%').height('100%').opacity(0.62)
      .onReady(() => this.redraw())
      .onTouch((event: TouchEvent) => this.touch(event))
      .accessibilityText('涂抹想要移除的部分')
  }
}
