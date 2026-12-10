import { ChartData } from '../model/Types';
import { T } from '../utils/I18n';

const MIN_DBM = -95;
const MAX_DBM = -25;
const Y_TICKS = [-30, -50, -70, -90];
const WINDOW_SAMPLES = 240;          // 2 分钟 × 每秒 2 次采样
const PAD_LEFT = 34;                 // 左侧 Y 轴刻度区
const PAD_BOTTOM = 18;               // 底部 X 轴刻度区
const PAD_TOP = 6;
const PAD_RIGHT = 4;

/**
 * RSSI 曲线：左侧 Y 轴为信号强度 (dBm)，底部 X 轴为时间（最近 2 分钟，右侧为现在）。
 * 曲线下方渐变填充，AP 切换时刻画淡紫色竖线。
 */
@Component
export struct RssiChart {
  @Prop @Watch('draw') data: ChartData = { rssi: [], marks: [] };
  private settings: RenderingContextSettings = new RenderingContextSettings(true);
  private ctx: CanvasRenderingContext2D = new CanvasRenderingContext2D(this.settings);
  private ready: boolean = false;

  private y(dbm: number, top: number, h: number): number {
    const v = Math.min(MAX_DBM, Math.max(MIN_DBM, dbm));
    return top + (MAX_DBM - v) / (MAX_DBM - MIN_DBM) * h;
  }

  draw(): void {
    if (!this.ready) {
      return;
    }
    const c = this.ctx;
    const w = c.width;
    const h = c.height;
    c.clearRect(0, 0, w, h);

    const left = PAD_LEFT;
    const right = w - PAD_RIGHT;
    const top = PAD_TOP;
    const bottom = h - PAD_BOTTOM;
    const plotW = right - left;
    const plotH = bottom - top;

    // ── Y 轴：网格线 + 刻度 ──
    c.font = '10vp sans-serif';
    c.textAlign = 'right';
    c.textBaseline = 'middle';
    c.lineWidth = 0.5;
    for (const t of Y_TICKS) {
      const yy = this.y(t, top, plotH);
      c.strokeStyle = '#E5E7EB';
      c.setLineDash([3, 3]);
      c.beginPath();
      c.moveTo(left, yy);
      c.lineTo(right, yy);
      c.stroke();
      c.fillStyle = '#9CA3AF';
      c.fillText(`${t}`, left - 6, yy);
    }
    c.setLineDash([]);

    // 坐标轴线
    c.strokeStyle = '#D1D5DB';
    c.lineWidth = 1;
    c.beginPath();
    c.moveTo(left, top);
    c.lineTo(left, bottom);
    c.lineTo(right, bottom);
    c.stroke();

    // ── X 轴：时间刻度 ──
    c.textBaseline = 'top';
    c.fillStyle = '#9CA3AF';
    const xLabels = [T('2 分钟前', '2 min ago'), T('1 分钟前', '1 min ago'), T('现在', 'now')];
    for (let i = 0; i < xLabels.length; i++) {
      const x = left + plotW * i / (xLabels.length - 1);
      c.textAlign = i === 0 ? 'left' : (i === xLabels.length - 1 ? 'right' : 'center');
      c.fillText(xLabels[i], x, bottom + 4);
      if (i > 0 && i < xLabels.length - 1) {
        c.strokeStyle = '#D1D5DB';
        c.beginPath();
        c.moveTo(x, bottom);
        c.lineTo(x, bottom + 3);
        c.stroke();
      }
    }
    // Y 轴单位
    c.textAlign = 'left';
    c.textBaseline = 'top';
    c.fillText('dBm', 0, 0);

    const pts = this.data.rssi;
    if (pts.length < 2) {
      c.textAlign = 'center';
      c.textBaseline = 'middle';
      c.fillStyle = '#9CA3AF';
      c.font = '12vp sans-serif';
      c.fillText(T('开始监测后显示信号变化', 'Signal appears once monitoring starts'), left + plotW / 2, top + plotH / 2);
      return;
    }

    // 最新的点贴在右边，按固定采样间隔向左排列
    const step = plotW / (WINDOW_SAMPLES - 1);
    const xOf = (i: number): number => right - (pts.length - 1 - i) * step;

    // AP 切换标记
    c.strokeStyle = '#C4B5FD';
    c.lineWidth = 1.5;
    for (const m of this.data.marks) {
      const x = xOf(m);
      c.beginPath();
      c.moveTo(x, top);
      c.lineTo(x, bottom);
      c.stroke();
    }

    // 曲线下方渐变填充
    const grad = c.createLinearGradient(0, top, 0, bottom);
    grad.addColorStop(0, 'rgba(0, 6, 207, 0.28)');
    grad.addColorStop(1, 'rgba(0, 6, 207, 0.0)');
    c.fillStyle = grad;
    c.beginPath();
    c.moveTo(xOf(0), bottom);
    for (let i = 0; i < pts.length; i++) {
      c.lineTo(xOf(i), this.y(pts[i], top, plotH));
    }
    c.lineTo(xOf(pts.length - 1), bottom);
    c.closePath();
    c.fill();

    // 曲线
    c.strokeStyle = '#0006CF';
    c.lineWidth = 2;
    c.lineJoin = 'round';
    c.beginPath();
    for (let i = 0; i < pts.length; i++) {
      const x = xOf(i);
      const yy = this.y(pts[i], top, plotH);
      if (i === 0) {
        c.moveTo(x, yy);
      } else {
        c.lineTo(x, yy);
      }
    }
    c.stroke();

    // 最新点
    const lx = xOf(pts.length - 1);
    const ly = this.y(pts[pts.length - 1], top, plotH);
    c.fillStyle = '#0006CF';
    c.beginPath();
    c.arc(lx, ly, 3.5, 0, Math.PI * 2);
    c.fill();
  }

  build() {
    Canvas(this.ctx)
      .width('100%')
      .height(170)
      .onReady(() => {
        this.ready = true;
        this.draw();
      })
  }
}
