import { fileIo } from '@kit.CoreFileKit';
import { RoamEvent, WifiSnapshot } from '../model/Types';
import { Survey, SurveyMeta, SurveyPoint, SurveyRoam } from '../model/Survey';
import { distanceM, LocationTracker } from './LocationTracker';
import { RoamMonitor } from './RoamMonitor';
import { T, isZh } from '../utils/I18n';

const MAX_ACC_M = 25;          // 精度差于 25 米的定位直接丢弃（室内 GPS 漂移）
const MAX_AGE_MS = 3000;
const MIN_MOVE_M = 2;          // 移动 ≥2 米才记新点
const STILL_EVERY_MS = 3000;   // 原地不动时每 3 秒补一个点，让同一位置的平均值更稳
const MAX_POINTS = 20000;
const SAVE_EVERY = 30;

/**
 * 漫游记录：一次“开始监测 → 停止”期间只要出现过至少一次 AP 切换，就保存为一条记录，
 * 内容包括切换事件、带位置的信号采样点和切换位置。没有发生切换的监测不保存。
 * 每条记录存为 filesDir/surveys/<id>.json，索引在 index.json。
 */
export class SurveyStore {
  readonly tracker: LocationTracker = new LocationTracker();
  current: Survey | null = null;
  private dir: string = '';
  private metas: SurveyMeta[] = [];
  private unsaved: number = 0;
  private listeners: Array<() => void> = [];

  init(ctx: Context): void {
    if (this.dir.length > 0) {
      return;
    }
    this.dir = ctx.filesDir + '/surveys';
    try {
      if (!fileIo.accessSync(this.dir)) {
        fileIo.mkdirSync(this.dir);
      }
      const idx = this.dir + '/index.json';
      if (fileIo.accessSync(idx)) {
        this.metas = (JSON.parse(fileIo.readTextSync(idx)) as SurveyMeta[])
          .filter((m: SurveyMeta) => (m.eventCount ?? 0) > 0);   // 旧版本的无切换记录不再展示
      }
    } catch (e) {
      this.metas = [];
    }
  }

  addListener(fn: () => void): void {
    this.listeners.push(fn);
  }

  removeListener(fn: () => void): void {
    const i = this.listeners.indexOf(fn);
    if (i >= 0) {
      this.listeners.splice(i, 1);
    }
  }

  private notify(): void {
    for (const l of this.listeners) {
      l();
    }
  }

  /** 已保存的记录（新的在前） */
  list(): SurveyMeta[] {
    return this.metas.slice().sort((a: SurveyMeta, b: SurveyMeta) => b.start - a.start);
  }

  // ───────────── 采集 ─────────────

  begin(): void {
    const now = Date.now();
    this.current = { id: `${now}`, start: now, end: now, ssid: '', points: [], roams: [], events: [] };
    this.unsaved = 0;
    this.tracker.start();
    this.notify();
  }

  end(): void {
    const s = this.current;
    this.tracker.stop();
    if (s === null) {
      return;
    }
    s.end = Date.now();
    if (s.events.length > 0) {
      this.save(s);
    } else {
      this.current = null;   // 没有发生切换：不算一条记录
    }
    this.notify();
  }

  /** 每次轮询调用：位置够新、够准，且移动了或停留够久才落点 */
  record(s: WifiSnapshot): void {
    const sv = this.current;
    if (sv === null || !s.connected || sv.points.length >= MAX_POINTS) {
      return;
    }
    const loc = this.tracker.fresh(MAX_AGE_MS, MAX_ACC_M);
    if (loc === null) {
      return;
    }
    const last = sv.points.length > 0 ? sv.points[sv.points.length - 1] : null;
    if (last !== null && last.bssid === s.bssid && s.time - last.t < STILL_EVERY_MS &&
      distanceM(last.lat, last.lon, loc.latitude, loc.longitude) < MIN_MOVE_M) {
      return;
    }
    const p: SurveyPoint = {
      t: s.time, lat: loc.latitude, lon: loc.longitude, acc: Math.round(loc.accuracy),
      rssi: s.rssi, bssid: s.bssid, ssid: s.ssid, band: s.band, ch: s.channel
    };
    sv.points.push(p);
    if (sv.ssid.length === 0) {
      sv.ssid = s.ssid;
    }
    sv.end = s.time;
    this.unsaved++;
    if (this.unsaved >= SAVE_EVERY && sv.events.length > 0) {
      this.save(sv);   // 已成为记录后中途也落盘，App 被杀掉不至于全丢
    }
  }

  /** 发生切换：记入事件；有可用定位时同时记下切换位置（精度放宽到 50 米） */
  mark(e: RoamEvent): void {
    const sv = this.current;
    if (sv === null) {
      return;
    }
    sv.events.push(e);   // 同一个对象，事后评估出的中断时长会自动带上
    const loc = this.tracker.fresh(5000, 50);
    if (loc !== null) {
      const r: SurveyRoam = {
        id: e.id, t: e.time, lat: loc.latitude, lon: loc.longitude, kind: e.kind,
        fromBssid: e.fromBssid, toBssid: e.toBssid, fromRssi: e.fromRssi, toRssi: e.toRssi,
        interruptionMs: e.interruptionMs
      };
      sv.roams.push(r);
    }
    this.save(sv);     // 第一次切换起正式成为一条记录；之后每次切换都落盘（切换不频繁，开销小）
    this.notify();     // 每次切换都通知，记录页的次数和列表才会实时更新
  }

  /** 事件评估完成后回填切换点的中断时长 */
  syncEvents(): void {
    const sv = this.current;
    if (sv === null) {
      return;
    }
    for (const r of sv.roams) {
      if (r.interruptionMs >= 0) {
        continue;
      }
      for (const e of sv.events) {
        if (e.id === r.id) {
          r.interruptionMs = e.interruptionMs;
          break;
        }
      }
    }
    if (sv.events.length > 0) {
      this.save(sv);   // 中断时长写入索引，历史记录里的“最长中断”随之更新
      this.notify();
    }
  }

  // ───────────── 存取 ─────────────

  load(id: string): Survey | null {
    if (this.current !== null && this.current.id === id) {
      return this.current;
    }
    try {
      const s = JSON.parse(fileIo.readTextSync(`${this.dir}/${id}.json`)) as Survey;
      if (s.events === undefined) {
        s.events = [];
      }
      return s;
    } catch (e) {
      return null;
    }
  }

  /** 所有记录合并成一份（用于“全部记录”地图） */
  loadAll(): Survey {
    const all: Survey = { id: '__all__', start: 0, end: 0, ssid: '', points: [], roams: [], events: [] };
    for (const m of this.list()) {
      const s = this.load(m.id);
      if (s === null) {
        continue;
      }
      all.points = all.points.concat(s.points);
      all.roams = all.roams.concat(s.roams.map((r: SurveyRoam): SurveyRoam => {
        const c: SurveyRoam = {
          id: r.id, t: r.t, lat: r.lat, lon: r.lon, kind: r.kind, fromBssid: r.fromBssid, toBssid: r.toBssid,
          fromRssi: r.fromRssi, toRssi: r.toRssi, interruptionMs: r.interruptionMs
        };
        c.id = Number(`${s.start % 1000000}${r.id}`);   // 不同记录的事件编号可能重复
        return c;
      }));
      all.events = all.events.concat(s.events);
      all.start = all.start === 0 ? s.start : Math.min(all.start, s.start);
      all.end = Math.max(all.end, s.end);
    }
    return all;
  }

  remove(id: string): void {
    try {
      fileIo.unlinkSync(`${this.dir}/${id}.json`);
    } catch (e) {
      // 忽略
    }
    this.metas = this.metas.filter((m: SurveyMeta) => m.id !== id);
    if (this.current !== null && this.current.id === id) {
      this.current = null;
    }
    this.writeIndex();
    this.notify();
  }

  private save(s: Survey): void {
    if (this.dir.length === 0) {
      return;
    }
    this.unsaved = 0;
    try {
      this.writeText(`${this.dir}/${s.id}.json`, JSON.stringify(s));
      let maxInt = -1;
      for (const e of s.events) {
        maxInt = Math.max(maxInt, e.interruptionMs);
      }
      const meta: SurveyMeta = {
        id: s.id, start: s.start, end: s.end, ssid: s.ssid, pointCount: s.points.length,
        roamCount: s.roams.length, eventCount: s.events.length, maxInterruptionMs: maxInt
      };
      this.metas = this.metas.filter((m: SurveyMeta) => m.id !== s.id);
      this.metas.push(meta);
      this.writeIndex();
    } catch (e) {
      // 存储失败不影响监测
    }
  }

  private writeIndex(): void {
    try {
      this.writeText(this.dir + '/index.json', JSON.stringify(this.metas));
    } catch (e) {
      // 忽略
    }
  }

  private writeText(path: string, text: string): void {
    const f = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
    try {
      fileIo.writeSync(f.fd, text);
    } finally {
      fileIo.closeSync(f);
    }
  }

  /** 一条记录导出为 CSV：每行一次切换，带切换位置（WGS84，无定位时为空） */
  static toCsv(s: Survey): string {
    const q = (v: string): string => RoamMonitor.csvCell(v);
    const head = !isZh() ? 'Time,Kind,From SSID,To SSID,From BSSID,To BSSID,From RSSI,To RSSI,From band,To band,' +
      'From channel,To channel,From IP,To IP,Gap ms,Interruption ms,Lost probes,Probes,Ping-pong,Same-AP band switch,' +
      'Latitude,Longitude' : '时间,类型,源SSID,目标SSID,源BSSID,目标BSSID,源RSSI,目标RSSI,源频段,目标频段,源信道,目标信道,' +
      '源IP,目标IP,断开时长ms,中断时长ms,丢包,探测数,乒乓,同AP切频,纬度,经度';
    const rows: string[] = [head];
    const list = s.events.slice().sort((a: RoamEvent, b: RoamEvent) => a.time - b.time);
    for (const e of list) {
      const r = s.roams.find((x: SurveyRoam) => x.id === e.id);
      rows.push([
        new Date(e.time).toISOString(), RoamMonitor.kindText(e.kind), q(e.fromSsid), q(e.toSsid),
        e.fromBssid, e.toBssid, `${e.fromRssi}`, `${e.toRssi}`, e.fromBand, e.toBand,
        `${e.fromChannel}`, `${e.toChannel}`, e.fromIp, e.toIp, `${e.gapMs}`, `${e.interruptionMs}`,
        `${e.lostProbes}`, `${e.totalProbes}`, e.pingPong ? T('是', 'yes') : T('否', 'no'), e.sameApRadio ? T('是', 'yes') : T('否', 'no'),
        r !== undefined ? r.lat.toFixed(7) : '', r !== undefined ? r.lon.toFixed(7) : ''
      ].join(','));
    }
    return rows.join('\n');
  }
}

export const surveys: SurveyStore = new SurveyStore();
