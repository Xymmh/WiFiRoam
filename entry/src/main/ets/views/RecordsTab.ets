import { MapComponent, mapCommon, map } from '@kit.MapKit';
import { AsyncCallback, BusinessError } from '@kit.BasicServicesKit';
import { geoLocationManager } from '@kit.LocationKit';
import { image } from '@kit.ImageKit';
import { picker, fileIo } from '@kit.CoreFileKit';
import { monitor, RoamMonitor } from '../services/RoamMonitor';
import { surveys, SurveyStore } from '../services/SurveyStore';
import { LocationTracker } from '../services/LocationTracker';
import { Survey, SurveyMeta, SurveyPoint, SurveyRoam } from '../model/Survey';
import { RoamEvent, RoamKind, RoamStats } from '../model/Types';
import { fmtDuration, fmtTime, requestLocation } from '../utils/Platform';
import { T, isZh, plural } from '../utils/I18n';
const MONTHS: string[] = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];


const ALL = '__all__';
const CELL_M = 5;                 // 网格边长（米）
const GOOD_DBM = -67;
const WEAK_DBM = -75;
// 统一配色：品牌蓝的深浅表示强弱，只有“弱覆盖 / 中断过长”用红色提示
const BRAND = '#0006CF';
const INK = '#11142B';
const SUB = '#8A8FA8';
const LINE = '#EEF0F5';
const ALERT = '#E5484D';
const SIG_COLORS = ['#0006CF', '#4C54E6', '#A3A8F2', '#E5484D'];   // ≥-60 / -60~-67 / -67~-75 / <-75
const AP_PALETTE = ['#0006CF', '#38BDF8', '#6366F1', '#0F766E', '#94A3B8',
  '#1E293B', '#A5B4FC', '#0EA5E9', '#475569', '#C7D2FE'];

function sigColor(rssi: number): string {
  if (rssi >= -60) {
    return SIG_COLORS[0];
  }
  if (rssi >= GOOD_DBM) {
    return SIG_COLORS[1];
  }
  if (rssi >= WEAK_DBM) {
    return SIG_COLORS[2];
  }
  return SIG_COLORS[3];
}

/** 一个 5×5 米网格的统计 */
interface Cell {
  key: string;
  i: number;
  j: number;
  sum: number;
  n: number;
  min: number;
  sess: number;                  // 该格数据所属记录的开始时间（叠加时只保留最新记录）
  counts: Map<string, number>;   // bssid → 采样次数
}

interface OffsetLL {
  lat: number;
  lon: number;
}

interface LegendItem {
  color: string;
  label: string;
}

/** '#RRGGBB' + 透明度 → 地图用的 ARGB 数值 */
function argb(hex: string, alpha: number): number {
  return (Math.round(alpha * 255) * 0x1000000) + parseInt(hex.substring(1), 16);
}

function tail(bssid: string): string {
  return bssid.length > 5 ? bssid.substring(bssid.length - 5) : bssid;
}

function dominant(c: Cell): string {
  let best = '';
  let bn = -1;
  c.counts.forEach((n: number, b: string) => {
    if (n > bn) {
      bn = n;
      best = b;
    }
  });
  return best;
}

function ms(v: number): string {
  return v < 0 ? '—' : (v >= 1000 ? `${(v / 1000).toFixed(1)} s` : `${v} ms`);
}

function dateText(t: number): string {
  const d = new Date(t);
  return isZh() ? `${d.getMonth() + 1}月${d.getDate()}日 ${fmtTime(t).substring(0, 5)}` :
    `${MONTHS[d.getMonth()]} ${d.getDate()} ${fmtTime(t).substring(0, 5)}`;
}

function durValue(v: number): string {
  return v < 0 ? '—' : (v < 1000 ? `${v}` : (v / 1000).toFixed(1));
}

function durUnit(v: number): string {
  return v < 0 ? '' : (v < 1000 ? 'ms' : 's');
}

/** 汇总数字。用 @Prop 而不是按值传参的 @Builder：后者在数值变化时不会刷新 */
@Component
struct StatCell {
  @Prop value: string = '';
  @Prop unit: string = '';
  @Prop label: string = '';
  @Prop alert: boolean = false;

  build() {
    Column({ space: 3 }) {
      Row({ space: 2 }) {
        Text(this.value)
          .fontSize(18)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.alert ? ALERT : INK)
          .maxLines(1)
        if (this.unit.length > 0) {
          Text(this.unit).fontSize(10).fontColor(SUB).margin({ bottom: 2 })
        }
      }
      .alignItems(VerticalAlign.Bottom)

      Text(this.label).fontSize(10).fontColor(SUB)
    }
    .alignItems(HorizontalAlign.Start)
  }
}

/**
 * 记录页：上方地图，下方是当前查看内容的统计、切换事件，以及全部记录列表。
 * - 监测进行中：显示本次监测（实时刷新）
 * - 选中某条记录：显示该次的地图与切换事件，可导出 CSV、删除
 * - 全部记录：所有记录的信号强度和切换位置叠加在一张图上
 */
@Component
export struct RecordsTab {
  @State mode: number = 0;                 // 0 信号强度 / 1 AP 覆盖
  @State title: string = '';
  @State subtitle: string = '';
  @State viewKind: number = 0;             // 0 全部 / 1 单条记录 / 2 进行中
  @State statPoints: number = 0;
  @State statGood: number = 0;
  @State statWeak: number = 0;
  @State statRoams: number = 0;
  @State statAvgInt: number = -1;
  @State statMaxInt: number = -1;
  @State legend: LegendItem[] = [];
  @State info: string = '';
  @State infoColor: string = INK;
  @State mapError: string = '';
  @State records: SurveyMeta[] = [];
  @State events: RoamEvent[] = [];
  @State selId: string = '';               // '' = 自动：进行中则看本次，否则看全部

  private ctrl: map.MapComponentController | null = null;
  private mapOptions: mapCommon.MapOptions = RecordsTab.initialOptions();
  private mapCallback: AsyncCallback<map.MapComponentController> =
    (err: BusinessError, c: map.MapComponentController) => {
      if (err) {
        this.mapError = T(`地图初始化失败（${err.code}）`, `Map failed to load (${err.code})`);
        return;
      }
      this.onMapReady(c);
    };

  private survey: Survey | null = null;
  private drawnId: string = '';
  private dLat: number = 0;
  private dLon: number = 0;
  private offLat: number = 0;              // WGS84 → 地图坐标系的偏移（国内为 GCJ-02）
  private offLon: number = 0;
  private offsetReady: boolean = false;
  private myLat: number = 0;
  private myLon: number = 0;
  private cells: Map<string, Cell> = new Map<string, Cell>();
  private polys: Map<string, map.MapPolygon> = new Map<string, map.MapPolygon>();
  private polyColor: Map<string, number> = new Map<string, number>();
  private polyKey: Map<string, string> = new Map<string, string>();
  private markers: Map<number, map.Marker> = new Map<number, map.Marker>();
  private markerRoam: Map<string, SurveyRoam> = new Map<string, SurveyRoam>();
  private track: map.MapPolyline | null = null;
  private apColor: Map<string, string> = new Map<string, string>();
  private apBand: Map<string, string> = new Map<string, string>();
  private roamIcon: image.PixelMap | undefined = undefined;
  private rendering: boolean = false;
  private renderAgain: boolean = false;    // 绘制途中又有新请求（如切换了记录），画完后补画一次
  private needFit: boolean = false;
  private timer: number = -1;
  private wasRunning: boolean = false;
  private onSurveys: () => void = () => this.pick(true);

  private static initialOptions(): mapCommon.MapOptions {
    const l = LocationTracker.lastKnown();
    const target: mapCommon.LatLng = l !== null ?
      { latitude: l.latitude, longitude: l.longitude } : { latitude: 30, longitude: 110 };
    return {
      position: { target: target, zoom: l !== null ? 18 : 3 },
      myLocationControlsEnabled: true,
      zoomControlsEnabled: false,
      compassControlsEnabled: false,
      scaleControlsEnabled: true,
      tiltGesturesEnabled: false
    };
  }

  aboutToAppear(): void {
    surveys.addListener(this.onSurveys);
    this.pick(true);
    this.timer = setInterval(() => this.tick(), 2000);
  }

  aboutToDisappear(): void {
    surveys.removeListener(this.onSurveys);
    clearInterval(this.timer);
  }

  // ───────────── 数据选择 ─────────────

  private isLive(): boolean {
    return monitor.running && surveys.current !== null;
  }

  /** reload：记录有增删时重新读取（“全部”视图需要重新合并） */
  private pick(reload: boolean): void {
    this.records = surveys.list();
    let id = this.selId;
    if (id.length > 0 && id !== ALL && this.records.find((m: SurveyMeta) => m.id === id) === undefined &&
      !(surveys.current !== null && surveys.current.id === id)) {
      id = '';
      this.selId = '';
    }
    if (id.length === 0) {
      id = this.isLive() && surveys.current !== null ? surveys.current.id : ALL;
    }
    if (id === ALL) {
      if (reload || this.survey === null || this.survey.id !== ALL) {
        this.survey = surveys.loadAll();
        this.drawnId = '';   // 合并后的数据整体重画
      }
      this.viewKind = 0;
    } else {
      this.survey = surveys.load(id);
      this.viewKind = this.isLive() && surveys.current !== null && id === surveys.current.id ? 2 : 1;
    }
    this.refreshHeader();
    this.render();
  }

  private tick(): void {
    const running = monitor.running;
    if (running !== this.wasRunning) {
      this.wasRunning = running;
      if (this.selId.length === 0) {
        this.pick(true);   // 开始 / 停止监测：自动切换到本次 / 全部
        return;
      }
    }
    if (running) {
      const l = surveys.tracker.last;
      if (l !== null && this.ctrl !== null) {
        this.myLat = l.latitude;
        this.myLon = l.longitude;
        try {
          this.ctrl.setMyLocation(l);
        } catch (e) {
          // 忽略
        }
      }
    }
    if (this.viewKind === 2) {
      this.refreshHeader();
      this.render();
    }
  }

  private refreshHeader(): void {
    const s = this.survey;
    if (this.viewKind === 0) {
      this.title = T('全部记录', 'All records');
      const n = this.records.length;
      this.subtitle = n > 0 ? T(`${n} 条记录 · 叠加显示所有测过的信号和切换位置`, `${plural(n, 'record', 'records')} · all measured signal and switch points`) : '';
    } else if (s === null) {
      this.title = T('记录不存在', 'Record not found');
      this.subtitle = '';
    } else if (this.viewKind === 2) {
      this.title = T('本次监测 · 进行中', 'Current run · in progress');
      const l = surveys.tracker.last;
      let gps = T('等待定位…', 'Waiting for location…');
      if (l !== null && Date.now() - l.timeStamp < 5000) {
        gps = l.accuracy > 25 ? T(`定位 ±${Math.round(l.accuracy)} m，暂不采点`, `GPS ±${Math.round(l.accuracy)} m, not sampling yet`) : T(`定位 ±${Math.round(l.accuracy)} m`, `GPS ±${Math.round(l.accuracy)} m`);
      }
      this.subtitle = `${fmtDuration(Date.now() - s.start)} · ${gps}` +
        (s.events.length === 0 ? T(' · 出现切换后自动保存', ' · saved after the first switch') : '');
    } else {
      this.title = dateText(s.start);
      this.subtitle = `${s.ssid.length > 0 ? s.ssid + ' · ' : ''}${T('时长', 'Duration')} ${fmtDuration(s.end - s.start)}`;
    }
    this.events = s !== null && this.viewKind !== 0 ?
      s.events.slice().sort((a: RoamEvent, b: RoamEvent) => b.time - a.time) : [];
  }

  // ───────────── 地图 ─────────────

  private onMapReady(c: map.MapComponentController): void {
    this.ctrl = c;
    try {
      c.setLanguage('zh');
    } catch (e) {
      // 忽略
    }
    try {
      c.setMyLocationEnabled(true);
      // 定位精度圈用很淡的品牌色，避免大块色斑盖住网格
      c.setMyLocationStyle({ radiusFillColor: 0x140006CF, anchorU: 0.5, anchorV: 0.5 }).catch(() => {});
    } catch (e) {
      // 无位置权限
    }
    const ev = c.getEventManager();
    ev.on('polygonClick', (p: map.MapPolygon) => this.onCellClick(p));
    ev.on('markerClick', (m: map.Marker) => this.onRoamClick(m));
    ev.on('mapClick', () => {
      this.info = '';
    });
    ev.on('error', (e: BusinessError) => {
      this.mapError = T(`地图服务不可用（${e.code}）`, `Map service unavailable (${e.code})`);
    });
    this.locateOnce();
    this.drawnId = '';
    this.render();
  }

  private async locateOnce(): Promise<void> {
    try {
      await requestLocation(this.getUIContext().getHostContext() as Context);
      if (this.ctrl !== null) {
        this.ctrl.setMyLocationEnabled(true);
      }
      const l = await geoLocationManager.getCurrentLocation();
      if (this.ctrl !== null) {
        this.ctrl.setMyLocation(l);
        this.myLat = l.latitude;
        this.myLon = l.longitude;
        // 默认以当前位置为中心；只有查看某一条历史记录时才缩放到该记录的范围
        if (this.viewKind !== 1) {
          await this.centerOnMe();
        }
      }
    } catch (e) {
      // 无权限或定位失败：保持默认视角
    }
  }

  private async centerOnMe(): Promise<void> {
    if (this.ctrl === null || this.myLat === 0) {
      return;
    }
    let off = { lat: this.offLat, lon: this.offLon } as OffsetLL;
    if (!this.offsetReady) {
      off = await this.offsetFor(this.myLat, this.myLon);
    }
    this.ctrl.animateCamera(map.newLatLng({ latitude: this.myLat + off.lat, longitude: this.myLon + off.lon }, 18), 400);
  }

  private async offsetFor(lat: number, lon: number): Promise<OffsetLL> {
    try {
      const ctx = this.getUIContext().getHostContext() as Context;
      const res = await map.rectifyCoordinate(ctx, [{
        coordinateType: mapCommon.CoordinateType.WGS84, location: { latitude: lat, longitude: lon }
      }]);
      if (res.length > 0) {
        return { lat: res[0].location.latitude - lat, lon: res[0].location.longitude - lon };
      }
    } catch (e) {
      // 失败则不纠偏
    }
    return { lat: 0, lon: 0 };
  }

  private toMap(lat: number, lon: number, raw: boolean = false): mapCommon.LatLng {
    if (raw && !this.offsetReady) {
      return { latitude: lat, longitude: lon };
    }
    return { latitude: lat + this.offLat, longitude: lon + this.offLon };
  }

  /** 地图在中国大陆/港澳使用 GCJ-02，其他地区使用 WGS84：用起点算一次偏移，几公里范围内误差 <1 米 */
  private async computeOffset(lat: number, lon: number): Promise<void> {
    this.offLat = 0;
    this.offLon = 0;
    try {
      const ctx = this.getUIContext().getHostContext() as Context;
      const src: mapCommon.CoordinateLatLng = {
        coordinateType: mapCommon.CoordinateType.WGS84,
        location: { latitude: lat, longitude: lon }
      };
      const res = await map.rectifyCoordinate(ctx, [src]);
      if (res.length > 0) {
        this.offLat = res[0].location.latitude - lat;
        this.offLon = res[0].location.longitude - lon;
      }
    } catch (e) {
      // 失败则不纠偏
    }
    this.offsetReady = true;
  }

  private clearOverlays(): void {
    if (this.ctrl !== null) {
      this.ctrl.clear();
    }
    this.polys.clear();
    this.polyColor.clear();
    this.polyKey.clear();
    this.markers.clear();
    this.markerRoam.clear();
    this.track = null;
    this.info = '';
  }

  private cellColor(c: Cell): number {
    if (this.mode === 1) {
      return argb(this.apColor.get(dominant(c)) ?? '#6B7280', 0.7);
    }
    return argb(sigColor(Math.round(c.sum / c.n)), 0.62);
  }

  private async render(): Promise<void> {
    if (this.rendering) {
      this.renderAgain = true;
      return;
    }
    this.rendering = true;
    try {
      do {
        this.renderAgain = false;
        try {
          await this.renderInner();
        } catch (e) {
          // 忽略单次绘制失败，下次刷新再试
        }
      } while (this.renderAgain);
    } finally {
      this.rendering = false;
    }
  }

  /** 增量绘制：新网格新增多边形，已有网格只改颜色；轨迹线整体更新；切换点只补新的 */
  private async renderInner(): Promise<void> {
    const s = this.survey;
    const c = this.ctrl;
    if (s === null) {
      this.clearOverlays();
      this.drawnId = '';
      this.cells.clear();
      this.updateStats();
      return;
    }
    if (s.id !== this.drawnId) {
      this.clearOverlays();
      this.drawnId = s.id;
      this.offsetReady = false;
      this.needFit = true;
      this.apColor.clear();
      this.apBand.clear();
    }
    const first: SurveyPoint | undefined = s.points.length > 0 ? s.points[0] : undefined;
    const lat0 = first !== undefined ? first.lat : (s.roams.length > 0 ? s.roams[0].lat : 0);
    const lon0 = first !== undefined ? first.lon : (s.roams.length > 0 ? s.roams[0].lon : 0);
    if (!this.offsetReady && (s.points.length > 0 || s.roams.length > 0)) {
      this.dLat = CELL_M / 111320;
      this.dLon = CELL_M / (111320 * Math.cos(lat0 * Math.PI / 180));
      await this.computeOffset(lat0, lon0);
    }

    // 1) 聚合网格
    this.cells.clear();
    for (const p of s.points) {
      if (!this.apColor.has(p.bssid)) {
        this.apColor.set(p.bssid, AP_PALETTE[this.apColor.size % AP_PALETTE.length]);
        this.apBand.set(p.bssid, p.band);
      }
      const i = Math.floor(p.lat / this.dLat);
      const j = Math.floor(p.lon / this.dLon);
      const key = `${i}_${j}`;
      const sess = this.sessionOf(p.t);
      let cell = this.cells.get(key);
      if (cell === undefined) {
        cell = { key: key, i: i, j: j, sum: 0, n: 0, min: 0, sess: sess, counts: new Map<string, number>() };
        this.cells.set(key, cell);
      } else if (sess > cell.sess) {
        // 更新的记录覆盖旧记录在这个位置的数据
        cell.sum = 0;
        cell.n = 0;
        cell.min = 0;
        cell.sess = sess;
        cell.counts.clear();
      } else if (sess < cell.sess) {
        continue;
      }
      cell.sum += p.rssi;
      cell.min = cell.n === 0 ? p.rssi : Math.min(cell.min, p.rssi);
      cell.n++;
      cell.counts.set(p.bssid, (cell.counts.get(p.bssid) ?? 0) + 1);
    }
    this.updateStats();
    if (c === null) {
      return;
    }

    // 2) 轨迹线：只在单次记录里画（全部记录叠加时多条轨迹首尾相连会误导）
    if (s.id !== ALL && s.points.length >= 2) {
      const pts: mapCommon.LatLng[] = s.points.map((p: SurveyPoint) => this.toMap(p.lat, p.lon));
      if (this.track === null) {
        this.track = await c.addPolyline({ points: pts, color: 0x8011142B, width: 2, zIndex: 1 });
      } else {
        this.track.setPoints(pts);
      }
    }

    // 3) 网格
    const list = Array.from(this.cells.values());
    for (const cell of list) {
      const color = this.cellColor(cell);
      const old = this.polys.get(cell.key);
      if (old !== undefined) {
        if (this.polyColor.get(cell.key) !== color) {
          old.setFillColor(color);
          this.polyColor.set(cell.key, color);
        }
        continue;
      }
      const la = cell.i * this.dLat;
      const lo = cell.j * this.dLon;
      const gap = 0.06;
      const pts: mapCommon.LatLng[] = [
        this.toMap(la + this.dLat * gap, lo + this.dLon * gap),
        this.toMap(la + this.dLat * gap, lo + this.dLon * (1 - gap)),
        this.toMap(la + this.dLat * (1 - gap), lo + this.dLon * (1 - gap)),
        this.toMap(la + this.dLat * (1 - gap), lo + this.dLon * gap)
      ];
      const poly = await c.addPolygon({
        points: pts, fillColor: color, strokeColor: 0x00000000, strokeWidth: 0, clickable: true, zIndex: 2
      });
      this.polys.set(cell.key, poly);
      this.polyColor.set(cell.key, color);
      this.polyKey.set(poly.getId(), cell.key);
    }

    // 4) 切换位置
    for (const r of s.roams) {
      if (this.markers.has(r.id)) {
        continue;
      }
      if (this.roamIcon === undefined) {
        this.roamIcon = this.makeRoamIcon();
      }
      const m = await c.addMarker({
        position: this.toMap(r.lat, r.lon), icon: this.roamIcon, anchorU: 0.5, anchorV: 0.5,
        clickable: true, zIndex: 5
      });
      this.markers.set(r.id, m);
      this.markerRoam.set(m.getId(), r);
    }

    if (this.needFit) {
      this.needFit = false;
      if (this.viewKind === 1 || this.myLat === 0) {
        this.fit();
      } else {
        await this.centerOnMe();
      }
    }
  }

  /** 采样点属于哪条记录（用记录开始时间表示）；单条记录视图下都相同 */
  private sessionOf(t: number): number {
    if (this.viewKind !== 0) {
      return 0;
    }
    for (const m of this.records) {
      if (t >= m.start && t <= m.end + 5000) {
        return m.start;
      }
    }
    return 0;
  }

  private makeRoamIcon(): image.PixelMap | undefined {
    try {
      const size = 22;
      const oc = new OffscreenCanvas(size, size);
      const g = oc.getContext('2d');
      g.fillStyle = '#FFFFFF';
      g.beginPath();
      g.arc(size / 2, size / 2, size / 2 - 1, 0, Math.PI * 2);
      g.fill();
      g.fillStyle = INK;
      g.beginPath();
      g.arc(size / 2, size / 2, size / 2 - 4, 0, Math.PI * 2);
      g.fill();
      g.fillStyle = '#FFFFFF';
      g.beginPath();
      g.arc(size / 2, size / 2, 2.5, 0, Math.PI * 2);
      g.fill();
      return g.getPixelMap(0, 0, size, size);
    } catch (e) {
      return undefined;
    }
  }

  private fit(): void {
    const s = this.survey;
    const c = this.ctrl;
    if (s === null || c === null || (s.points.length === 0 && s.roams.length === 0)) {
      return;
    }
    let n = -90;
    let so = 90;
    let e = -180;
    let w = 180;
    const add = (lat: number, lon: number) => {
      n = Math.max(n, lat);
      so = Math.min(so, lat);
      e = Math.max(e, lon);
      w = Math.min(w, lon);
    };
    for (const p of s.points) {
      add(p.lat, p.lon);
    }
    for (const r of s.roams) {
      add(r.lat, r.lon);
    }
    if (n - so < 0.0003 && e - w < 0.0003) {
      c.animateCamera(map.newLatLng(this.toMap((n + so) / 2, (e + w) / 2), 19));
      return;
    }
    const b: mapCommon.LatLngBounds = { northeast: this.toMap(n, e), southwest: this.toMap(so, w) };
    c.animateCamera(map.newLatLngBounds(b, 60));
  }

  private updateStats(): void {
    const s = this.survey;
    let good = 0;
    let weak = 0;
    this.cells.forEach((c: Cell) => {
      const avg = c.sum / c.n;
      if (avg >= GOOD_DBM) {
        good++;
      }
      if (avg < WEAK_DBM) {
        weak++;
      }
    });
    const total = this.cells.size;
    this.statPoints = s !== null ? s.points.length : 0;
    this.statGood = total > 0 ? Math.round(good * 100 / total) : -1;
    this.statWeak = weak;
    const st: RoamStats = RoamMonitor.statsOf(s !== null ? s.events : []);
    this.statRoams = s !== null ? s.events.length : 0;
    this.statAvgInt = st.avgInterruption;
    this.statMaxInt = st.maxInterruption;
    this.updateLegend();
  }

  private updateLegend(): void {
    if (this.mode === 0) {
      this.legend = [
        { color: SIG_COLORS[0], label: '≥-60' },
        { color: SIG_COLORS[1], label: '-67' },
        { color: SIG_COLORS[2], label: '-75' },
        { color: SIG_COLORS[3], label: T('弱', 'weak') }
      ];
      return;
    }
    const area = new Map<string, number>();
    this.cells.forEach((c: Cell) => {
      const b = dominant(c);
      area.set(b, (area.get(b) ?? 0) + 1);
    });
    const keys = Array.from(area.keys()).sort((a: string, b: string) => (area.get(b) ?? 0) - (area.get(a) ?? 0));
    const items: LegendItem[] = [];
    for (const k of keys.slice(0, 6)) {
      items.push({ color: this.apColor.get(k) ?? '#6B7280', label: `${tail(k)} ${this.apBand.get(k) ?? ''}` });
    }
    if (keys.length > 6) {
      items.push({ color: '#D1D5DB', label: T(`等 ${keys.length} 个`, `${keys.length} total`) });
    }
    this.legend = items;
  }

  private setMode(m: number): void {
    if (this.mode === m) {
      return;
    }
    this.mode = m;
    this.info = '';
    this.updateLegend();
    this.render();
  }

  private onCellClick(p: map.MapPolygon): void {
    const key = this.polyKey.get(p.getId());
    const c = key !== undefined ? this.cells.get(key) : undefined;
    if (c === undefined) {
      return;
    }
    const avg = Math.round(c.sum / c.n);
    const b = dominant(c);
    const more = c.counts.size > 1 ? T(`（此处共 ${c.counts.size} 个 AP）`, ` (${c.counts.size} APs here)`) : '';
    this.info = isZh() ? `平均 ${avg} dBm · 最差 ${c.min} dBm · ${c.n} 次采样\n主要 AP ${b} ${this.apBand.get(b) ?? ''}${more}` :
      `Avg ${avg} dBm · worst ${c.min} dBm · ${plural(c.n, 'sample', 'samples')}\nMain AP ${b} ${this.apBand.get(b) ?? ''}${more}`;
    this.infoColor = sigColor(avg);
  }

  private onRoamClick(m: map.Marker): void {
    const r = this.markerRoam.get(m.getId());
    if (r === undefined) {
      return;
    }
    const cut = r.interruptionMs < 0 ? T('中断未测', 'Interruption not measured') : `${T('中断', 'Interruption')} ${ms(r.interruptionMs)}`;
    this.info = `${dateText(r.t)}  ${RoamMonitor.kindText(r.kind as RoamKind)}  ·  ${cut}\n` +
      `${tail(r.fromBssid)} (${r.fromRssi} dBm) → ${tail(r.toBssid)} (${r.toRssi} dBm)`;
    this.infoColor = INK;
  }

  // ───────────── 记录操作 ─────────────

  private select(id: string): void {
    this.selId = id;
    this.info = '';
    this.pick(false);
  }

  private confirmDelete(m: SurveyMeta): void {
    if (monitor.running && surveys.current !== null && m.id === surveys.current.id) {
      this.toast(T('正在监测中，停止后才能删除', 'Stop monitoring before deleting this record'));
      return;
    }
    this.getUIContext().showAlertDialog({
      title: T('删除记录', 'Delete record'),
      message: T(`删除 ${dateText(m.start)} 的记录（${m.eventCount} 次切换、${m.pointCount} 个信号采样点）？删除后无法恢复。`,
        `Delete the record from ${dateText(m.start)} (${plural(m.eventCount, 'switch', 'switches')}, ${plural(m.pointCount, 'signal sample', 'signal samples')})? This can't be undone.`),
      primaryButton: { value: T('取消', 'Cancel'), action: () => {} },
      secondaryButton: {
        value: T('删除', 'Delete'),
        fontColor: '#DC2626',
        action: () => {
          if (this.selId === m.id) {
            this.selId = '';
          }
          surveys.remove(m.id);
        }
      }
    });
  }

  private async exportCsv(): Promise<void> {
    const s = this.survey;
    if (s === null || s.events.length === 0) {
      this.toast(T('没有可导出的切换事件', 'No switch events to export'));
      return;
    }
    try {
      const opt = new picker.DocumentSaveOptions();
      const d = new Date(this.viewKind === 0 ? Date.now() : s.start);
      const two = (v: number): string => v < 10 ? `0${v}` : `${v}`;
      opt.newFileNames = [`wifi-roam-${this.viewKind === 0 ? 'all-' : ''}${d.getFullYear()}${two(d.getMonth() + 1)}` +
        `${two(d.getDate())}-${two(d.getHours())}${two(d.getMinutes())}.csv`];
      const uris = await new picker.DocumentViewPicker(this.getUIContext().getHostContext() as Context).save(opt);
      if (uris.length === 0) {
        return;
      }
      const csv: string = '\uFEFF' + SurveyStore.toCsv(s);   // BOM：Excel 正确识别中文
      const f: fileIo.File = await fileIo.open(uris[0],
        fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        await fileIo.write(f.fd, csv);
      } finally {
        await fileIo.close(f);
      }
      this.toast(T('已导出', 'Exported'));
    } catch (e) {
      this.toast(T(`导出失败：${(e as Error).message}`, `Export failed: ${(e as Error).message}`));
    }
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message });
    } catch (e) {
      // 忽略
    }
  }

  // ───────────── UI ─────────────

  @Builder
  StatDivider() {
    Divider().vertical(true).height(26).color(LINE).strokeWidth(1).margin({ right: 12 })
  }

  /** 地图左上角的图例：信号强弱色带 + 切换点 */
  @Builder
  MapLegend() {
    Row({ space: 8 }) {
      Text(T('强', 'Strong')).fontSize(10).fontColor('#4B5068')
      Row() {
        ForEach(SIG_COLORS, (c: string, i: number) => {
          Row()
            .width(14)
            .height(6)
            .backgroundColor(c)
            .opacity(0.85)
            .borderRadius(i === 0 ? { topLeft: 3, bottomLeft: 3 } :
              (i === SIG_COLORS.length - 1 ? { topRight: 3, bottomRight: 3 } : 0))
        }, (c: string) => c)
      }
      Text(T('弱', 'Weak')).fontSize(10).fontColor('#4B5068')
      Divider().vertical(true).height(10).color('#DADCE5')
      Stack() {
        Circle().width(10).height(10).fill(Color.White).stroke('#DADCE5').strokeWidth(1)
        Circle().width(6).height(6).fill(INK)
      }
      Text(T('切换点', 'Switch')).fontSize(10).fontColor('#4B5068')
    }
    .padding({ left: 10, right: 10, top: 6, bottom: 6 })
    .borderRadius(14)
    .backgroundColor('#F2FFFFFF')
    .shadow({ radius: 8, color: '#1A000000', offsetY: 2 })
    .margin({ top: 10, left: 10 })
  }

  @Builder
  EventRow(e: RoamEvent) {
    Row({ space: 10 }) {
      Text(fmtTime(e.time).substring(0, 5))
        .fontSize(12)
        .fontFamily('monospace')
        .fontColor(SUB)
        .width(42)
      Column({ space: 2 }) {
        Row({ space: 6 }) {
          Text(`${tail(e.fromBssid)} → ${tail(e.toBssid)}`)
            .fontSize(13)
            .fontFamily('monospace')
            .fontColor(INK)
            .maxLines(1)
          Text(RoamMonitor.kindText(e.kind))
            .fontSize(9)
            .fontColor('#4B5068')
            .padding({ left: 5, right: 5, top: 1, bottom: 1 })
            .borderRadius(4)
            .backgroundColor('#F2F3F8')
        }
        Text(`${e.fromRssi} → ${e.toRssi} dBm · ${e.toBand}${e.pingPong ? T(' · 乒乓', ' · ping-pong') : ''}${e.sameApRadio ? T(' · 同AP切频', ' · same-AP band switch') : ''}`)
          .fontSize(10)
          .fontColor(e.pingPong ? ALERT : SUB)
          .maxLines(1)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Text(e.evaluated ? ms(e.interruptionMs) : T('评估中', 'Measuring'))
        .fontSize(12)
        .fontWeight(FontWeight.Medium)
        .fontFamily('monospace')
        .fontColor(e.interruptionMs > 1000 ? ALERT : (e.evaluated ? INK : SUB))
    }
    .width('100%')
    .padding({ top: 9, bottom: 9 })
    .border({ width: { top: 0.5 }, color: LINE })
  }

  @Builder
  RecordRow(m: SurveyMeta) {
    Row({ space: 12 }) {
      Column() {
        Text(`${new Date(m.start).getDate()}`)
          .fontSize(15)
          .fontWeight(FontWeight.Bold)
          .fontColor(this.selId === m.id ? Color.White : INK)
        Text(isZh() ? `${new Date(m.start).getMonth() + 1}月` : MONTHS[new Date(m.start).getMonth()])
          .fontSize(9)
          .fontColor(this.selId === m.id ? '#CCFFFFFF' : SUB)
      }
      .width(36)
      .height(36)
      .justifyContent(FlexAlign.Center)
      .borderRadius(10)
      .backgroundColor(this.selId === m.id ? BRAND : '#F2F3F8')

      Column({ space: 2 }) {
        Text(`${fmtTime(m.start).substring(0, 5)}${m.ssid.length > 0 ? '  ' + m.ssid : ''}`)
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(INK)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(T(`${m.eventCount} 次切换 · 最大中断 ${ms(m.maxInterruptionMs)} · ${fmtDuration(m.end - m.start)}`,
          `${plural(m.eventCount, 'switch', 'switches')} · max ${ms(m.maxInterruptionMs)} · ${fmtDuration(m.end - m.start)}`))
          .fontSize(11)
          .fontColor(m.maxInterruptionMs > 1000 ? ALERT : SUB)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      SymbolGlyph($r('sys.symbol.trash'))
        .fontSize(16)
        .fontColor(['#B4B8C8'])
        .padding(6)
        .onClick(() => this.confirmDelete(m))
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
    .border({ width: { top: 0.5 }, color: LINE })
    .onClick(() => this.select(this.selId === m.id ? ALL : m.id))
  }

  build() {
    Column({ space: 10 }) {
      // 地图
      Stack({ alignContent: Alignment.TopStart }) {
        MapComponent({ mapOptions: this.mapOptions, mapCallback: this.mapCallback })
          .width('100%')
          .height('100%')

        if (this.statPoints > 0 || this.statRoams > 0) {
          this.MapLegend()
        }

        // 地图点选网格 / 切换点时的详情
        if (this.info.length > 0) {
          Text(this.info)
            .fontSize(12)
            .fontColor(INK)
            .lineHeight(18)
            .padding({ left: 10, right: 10, top: 8, bottom: 8 })
            .borderRadius(12)
            .backgroundColor('#F7FFFFFF')
            .border({ width: { left: 3 }, color: this.infoColor })
            .shadow({ radius: 8, color: '#1A000000', offsetY: 2 })
            .margin({ top: 46, left: 10, right: 10 })
        }

        if (this.mapError.length > 0) {
          Text(this.mapError)
            .fontSize(12)
            .fontColor(INK)
            .backgroundColor('#F2FFFFFF')
            .borderRadius(10)
            .padding(10)
            .margin({ top: 56, left: 16, right: 16 })
        }
      }
      .width('100%')
      .height(this.viewKind === 0 ? '56%' : '44%')
      .animation({ duration: 250, curve: Curve.Friction })
      .borderRadius(20)
      .clip(true)

      Scroll() {
        Column({ space: 10 }) {
          // 当前查看内容：单条记录 / 进行中；叠加视图下没有记录时显示引导
          if (this.viewKind !== 0 || this.records.length === 0) {
          Column({ space: 14 }) {
            Row({ space: 8 }) {
              if (this.viewKind === 1) {
                SymbolGlyph($r('sys.symbol.chevron_left'))
                  .fontSize(16)
                  .fontColor([BRAND])
                  .onClick(() => this.select(ALL))
              }
              Column({ space: 2 }) {
                Row({ space: 6 }) {
                  if (this.viewKind === 2) {
                    Circle().width(7).height(7).fill(BRAND)
                  }
                  Text(this.title).fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK)
                }
                if (this.subtitle.length > 0) {
                  Text(this.subtitle)
                    .fontSize(11)
                    .fontColor(SUB)
                    .maxLines(1)
                    .textOverflow({ overflow: TextOverflow.Ellipsis })
                }
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              if (this.statRoams > 0) {
                Row({ space: 4 }) {
                  SymbolGlyph($r('sys.symbol.square_and_arrow_down')).fontSize(13).fontColor([BRAND])
                  Text('CSV').fontSize(12).fontWeight(FontWeight.Medium).fontColor(BRAND)
                }
                .padding({ left: 10, right: 12, top: 6, bottom: 6 })
                .borderRadius(14)
                .border({ width: 1, color: '#D6D8F7' })
                .onClick(() => this.exportCsv())
              }
            }
            .width('100%')

            if (this.survey === null || (this.statRoams === 0 && this.statPoints === 0)) {
              Text(this.viewKind === 2 ?
                T('走动起来，信号强度会按位置画在地图上；发生第一次 AP 切换后，本次监测会保存为一条记录。', 'Walk around and signal strength is drawn on the map by location. The run is saved as a record after the first AP switch.') :
                T('还没有记录。在“检测”页点悬浮按钮开始监测，走动中发生 AP 切换后会自动保存为记录。GPS 在室外和靠窗走廊最准。', 'No records yet. Tap the floating button on the Live tab to start; a run is saved once an AP switch happens. GPS works best outdoors or near windows.'))
                .fontSize(12)
                .fontColor(SUB)
                .lineHeight(18)
            } else {
              Row() {
                StatCell({ value: `${this.statRoams}`, unit: T('次', ''), label: T('切换', 'Switches') })
                  .layoutWeight(1)
                this.StatDivider()
                StatCell({
                  value: durValue(this.statAvgInt), unit: durUnit(this.statAvgInt),
                  label: T('平均中断', 'Avg cut'), alert: this.statAvgInt > 1000
                })
                  .layoutWeight(1)
                this.StatDivider()
                StatCell({
                  value: durValue(this.statMaxInt), unit: durUnit(this.statMaxInt),
                  label: T('最大中断', 'Max cut'), alert: this.statMaxInt > 1000
                })
                  .layoutWeight(1)
                this.StatDivider()
                StatCell({
                  value: this.statGood < 0 ? '—' : `${this.statGood}`, unit: this.statGood < 0 ? '' : '%',
                  label: this.statWeak > 0 ? T(`优良 · 弱 ${this.statWeak} 格`, `Good · ${this.statWeak} weak`) : T('优良覆盖', 'Good coverage'),
                  alert: this.statGood >= 0 && this.statGood < 60
                })
                  .layoutWeight(1)
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)

            }

            // 单条记录 / 进行中：列出切换事件
            if (this.viewKind !== 0 && this.events.length > 0) {
              Column() {
                ForEach(this.events, (e: RoamEvent) => {
                  this.EventRow(e)
                }, (e: RoamEvent) => `${e.id}_${e.time}_${e.evaluated}`)
              }
              .width('100%')
            }
          }
          .width('100%')
          .padding(16)
          .backgroundColor(Color.White)
          .borderRadius(20)
          }

          // 记录列表
          if (this.records.length > 0) {
            Column() {
              Row() {
                Text(T('历史记录', 'History')).fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1)
                Text(this.viewKind === 1 ? T('再点一次返回全部', 'Tap again to show all') : T(`地图显示全部 ${this.records.length} 条`, `All ${this.records.length} on map`))
                  .fontSize(11)
                  .fontColor(SUB)
              }
              .width('100%')
              .margin({ bottom: 4 })

              ForEach(this.records, (m: SurveyMeta) => {
                this.RecordRow(m)
              }, (m: SurveyMeta) => `${m.id}_${m.eventCount}_${m.pointCount}_${m.maxInterruptionMs}_${this.selId === m.id}`)
            }
            .width('100%')
            .padding({ left: 16, right: 16, top: 14, bottom: 6 })
            .backgroundColor(Color.White)
            .borderRadius(20)
          }
        }
        .padding({ bottom: 16 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
      .edgeEffect(EdgeEffect.Spring)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 12, right: 12, top: 4 })
  }
}
