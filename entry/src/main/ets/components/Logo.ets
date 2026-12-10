import { T } from '../utils/I18n';
/**
 * 品牌图标：渐变圆角方块 + 白色 Wi-Fi 弧线，右上角一个“漫游”小箭头。
 */
@Component
export struct LogoMark {
  @Prop dim: number = 36;
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);

  private draw(): void {
    const c = this.ctx;
    const s = this.dim;
    c.clearRect(0, 0, s, s);
    const cx = s * 0.44;
    const cy = s * 0.72;

    c.strokeStyle = '#FFFFFF';
    c.lineCap = 'round';
    c.lineWidth = s * 0.075;
    const radii = [0.16, 0.30, 0.44];
    for (const r of radii) {
      c.beginPath();
      c.arc(cx, cy, s * r, Math.PI * 1.25, Math.PI * 1.75);
      c.stroke();
    }
    c.fillStyle = '#FFFFFF';
    c.beginPath();
    c.arc(cx, cy, s * 0.06, 0, Math.PI * 2);
    c.fill();

    // 漫游箭头（右上角弧形箭头）
    const ax = s * 0.76;
    const ay = s * 0.30;
    c.lineWidth = s * 0.06;
    c.strokeStyle = '#A5F3FC';
    c.beginPath();
    c.arc(ax, ay, s * 0.11, Math.PI * 0.9, Math.PI * 2.1);
    c.stroke();
    c.fillStyle = '#A5F3FC';
    c.beginPath();
    c.moveTo(ax + s * 0.15, ay + s * 0.02);
    c.lineTo(ax + s * 0.05, ay + s * 0.02);
    c.lineTo(ax + s * 0.11, ay + s * 0.11);
    c.closePath();
    c.fill();
  }

  build() {
    Stack() {
      Canvas(this.ctx)
        .width(this.dim)
        .height(this.dim)
        .onReady(() => this.draw())
    }
    .width(this.dim)
    .height(this.dim)
    .borderRadius(this.dim * 0.28)
    .linearGradient({
      angle: 135,
      colors: [['#0006CF', 0.0], ['#0006CF', 1.0]]
    })
    .shadow({ radius: 8, color: '#400006CF', offsetY: 3 })
  }
}

/** 品牌字样：“WiFiRoam” + 中文副标题 */
@Component
export struct BrandHeader {
  build() {
    Row({ space: 10 }) {
      Column({ space: 1 }) {
        Text() {
          Span('WiFi')
            .fontColor('#111827')
          Span('Roam')
            .fontColor('#0006CF')
        }
        .fontSize(21)
        .fontWeight(FontWeight.Bolder)
        .letterSpacing(-0.3)

        Text(T('漫游检测', 'ROAM MONITOR'))
          .fontSize(10)
          .fontColor('#9CA3AF')
          .letterSpacing(4)
      }
      .alignItems(HorizontalAlign.Start)
    }
    .width('100%')
    .padding({ left: 18, right: 18, top: 10, bottom: 10 })
  }
}
