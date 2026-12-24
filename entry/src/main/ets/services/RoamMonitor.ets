import { ApInfo, RoamEvent, RoamKind, RoamStats, RssiSample, WifiSnapshot } from '../model/Types';
import { WifiService } from './WifiService';
import { Prober } from './Prober';
import { surveys } from './SurveyStore';
import { T, isZh } from '../utils/I18n';

const POLL_MS = 500;
const EVAL_BEFORE_MS = 3000;   // 评估窗口：事件前 3 秒
const EVAL_AFTER_MS = 5000;    // 评估窗口：事件后 5 秒
const PING_PONG_MS = 10000;
const MAX_RSSI_SAMPLES = 600;  // 5 分钟

/**
 * Wi-Fi 漫游监测核心：
 * 每 500ms 读取一次连接信息，BSSID 变化即视为一次漫游；同时 Prober 持续做 TCP 探测，
 * 事件发生 5 秒后结合探测结果计算业务中断时长与丢包数。
 */
export class RoamMonitor {
  running: boolean = false;
  startTime: number = 0;
  current: WifiSnapshot = WifiService.empty();
  apSince: number = 0;
  events: RoamEvent[] = [];          // 新的在前
  rssi: RssiSample[] = [];
  location: string = '';
  stickyHint: string = '';           // 粘滞提示
  readonly prober: Prober = new Prober();

  private prev: WifiSnapshot | null = null;
  private lastConnected: WifiSnapshot | null = null;
  private disconnectAt: number = 0;
  private timer: number = -1;
  private busy: boolean = false;
  private tickCount: number = 0;
  private nextId: number = 1;
  private listeners: Array<() => void> = [];
  private roamListeners: Array<(e: RoamEvent) => void> = [];

  /** 每次检测到切换时回调（用于震动、顶部横幅提醒） */
  addRoamListener(fn: (e: RoamEvent) => void): void {
    this.roamListeners.push(fn);
  }

  removeRoamListener(fn: (e: RoamEvent) => void): void {
    const i = this.roamListeners.indexOf(fn);
    if (i >= 0) {
      this.roamListeners.splice(i, 1);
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

  start(): void {
    if (this.running) {
      return;
    }
    this.running = true;
    this.startTime = Date.now();
    this.prev = null;
    this.lastConnected = null;
    this.events = [];          // 每次监测单独成一条记录
    this.rssi = [];
    this.prober.start();
    surveys.begin();
    this.timer = setInterval(() => {
      this.tick();
    }, POLL_MS);
    this.tick();
  }

  stop(): void {
    this.running = false;
    clearInterval(this.timer);
    this.prober.stop();
    surveys.end();
    this.notify();
  }

  clear(): void {
    this.events = [];
    this.rssi = [];
    this.prober.samples = [];
    this.notify();
  }

  /** 未在监测时也可单次刷新当前连接 */
  async refreshOnce(): Promise<void> {
    this.current = await WifiService.snapshot();
    this.updateSticky();
    this.notify();
  }

  private async tick(): Promise<void> {
    if (this.busy || !this.running) {
      return;
    }
    this.busy = true;
    try {
      const s = await WifiService.snapshot();
      this.current = s;
      if (s.connected) {
        this.prober.gateway = s.gateway;
        this.rssi.push({ time: s.time, rssi: s.rssi, bssid: s.bssid });
        if (this.rssi.length > MAX_RSSI_SAMPLES) {
          this.rssi.splice(0, this.rssi.length - MAX_RSSI_SAMPLES);
        }
      }
      this.detect(s);
      surveys.record(s);
      this.evaluatePending();
      this.tickCount++;
      if (this.tickCount % 4 === 0) {
        this.updateSticky();
      }
    } finally {
      this.busy = false;
      this.notify();
    }
  }

  private detect(s: WifiSnapshot): void {
    const p = this.prev;
    this.prev = s;
    if (p === null) {
      if (s.connected) {
        this.apSince = s.time;
      }
      return;
    }
    if (p.connected && s.connected) {
      if (p.bssid !== s.bssid) {
        this.addEvent(p, s, p.ssid === s.ssid ? RoamKind.L2 : RoamKind.SWITCH, 0);
      }
    } else if (p.connected && !s.connected) {
      this.lastConnected = p;
      this.disconnectAt = s.time;
    } else if (!p.connected && s.connected && this.lastConnected !== null) {
      const lc = this.lastConnected;
      this.lastConnected = null;
      const kind = lc.ssid === s.ssid ? RoamKind.RECONNECT : RoamKind.SWITCH;
      this.addEvent(lc, s, kind, s.time - this.disconnectAt);
    } else if (!p.connected && s.connected) {
      this.apSince = s.time;
    }
  }

  private addEvent(from: WifiSnapshot, to: WifiSnapshot, kind: RoamKind, gapMs: number): void {
    const last = this.events.length > 0 ? this.events[0] : undefined;
    // 乒乓 = 在两个 AP 之间来回跳；同一个 AP 断线重连不算
    const pingPong = last !== undefined && kind !== RoamKind.SWITCH && from.bssid !== to.bssid &&
      last.fromBssid === to.bssid && last.toBssid === from.bssid && to.time - last.time < PING_PONG_MS;
    const e: RoamEvent = {
      id: this.nextId++,
      time: to.time,
      kind: kind,
      location: this.location,
      fromSsid: from.ssid,
      toSsid: to.ssid,
      fromBssid: from.bssid,
      toBssid: to.bssid,
      fromRssi: from.rssi,
      toRssi: to.rssi,
      fromChannel: from.channel,
      toChannel: to.channel,
      fromBand: from.band,
      toBand: to.band,
      fromIp: from.ip,
      toIp: to.ip,
      ipChanged: false,
      gapMs: gapMs,
      sameApRadio: from.bssid !== to.bssid && WifiService.sameRadioGroup(from.bssid, to.bssid),
      pingPong: pingPong,
      evaluated: false,
      interruptionMs: -1,
      lostProbes: 0,
      totalProbes: 0
    };
    this.events.unshift(e);
    surveys.mark(e);
    this.apSince = to.time;
    for (const l of this.roamListeners) {
      try {
        l(e);
      } catch (err) {
        // 提醒失败不影响记录
      }
    }
  }

  /** 事件发生 5 秒后：复查 IP 是否变化，并用探测数据计算中断时长 */
  private evaluatePending(): void {
    const now = Date.now();
    for (const e of this.events) {
      if (e.evaluated || now - e.time < EVAL_AFTER_MS) {
        continue;
      }
      if (this.current.connected && this.current.bssid === e.toBssid && this.current.ip.length > 0) {
        e.toIp = this.current.ip;
      }
      e.ipChanged = e.fromIp.length > 0 && e.toIp.length > 0 && e.fromIp !== e.toIp;
      if (e.kind === RoamKind.L2 && e.ipChanged) {
        e.kind = RoamKind.L3;
      }

      const start = e.time - e.gapMs - EVAL_BEFORE_MS;
      const end = e.time + EVAL_AFTER_MS;
      let total = 0;
      let lost = 0;
      let failStart = -1;
      let maxOutage = 0;
      for (const s of this.prober.samples) {
        if (s.time < start || s.time > end) {
          continue;
        }
        total++;
        if (!s.ok) {
          lost++;
          if (failStart < 0) {
            failStart = s.time;
          }
        } else if (failStart >= 0) {
          maxOutage = Math.max(maxOutage, s.time - failStart);
          failStart = -1;
        }
      }
      if (failStart >= 0) {
        maxOutage = Math.max(maxOutage, end - failStart);
      }
      e.totalProbes = total;
      e.lostProbes = lost;
      e.interruptionMs = total > 0 ? maxOutage : -1;
      e.evaluated = true;
      surveys.syncEvents();
    }
  }

  /** 当前 AP 信号弱、而同 SSID 下有明显更强的 AP 时，提示终端“粘滞” */
  private updateSticky(): void {
    const c = this.current;
    this.stickyHint = '';
    if (!c.connected || c.rssi > -72) {
      return;
    }
    const best: ApInfo | undefined = WifiService.scanAps(c.bssid)
      .find((a: ApInfo) => a.ssid === c.ssid && !a.isCurrent);
    if (best !== undefined && best.rssi >= c.rssi + 10) {
      this.stickyHint = isZh() ? `当前 AP 信号 ${c.rssi} dBm，附近同名 AP ${best.bssid} 有 ${best.rssi} dBm ` +
        `（强 ${best.rssi - c.rssi} dB），终端仍未漫游，可能存在粘滞。` :
        `Current AP is at ${c.rssi} dBm while ${best.bssid} on the same SSID has ${best.rssi} dBm ` +
        `(${best.rssi - c.rssi} dB stronger), yet the device hasn't roamed. It may be sticky.`;
    }
  }

  stats(): RoamStats {
    return RoamMonitor.statsOf(this.events);
  }

  static statsOf(events: RoamEvent[]): RoamStats {
    const st: RoamStats = {
      roams: 0, l3: 0, reconnects: 0, switches: 0, pingPong: 0,
      avgTriggerRssi: 0, avgGain: 0, avgInterruption: -1, maxInterruption: -1, bssidCount: 0
    };
    const bssids = new Set<string>();
    let rssiSum = 0;
    let gainSum = 0;
    let intSum = 0;
    let intCount = 0;
    for (const e of events) {
      bssids.add(e.fromBssid);
      bssids.add(e.toBssid);
      if (e.kind === RoamKind.SWITCH) {
        st.switches++;
        continue;
      }
      if (e.kind === RoamKind.RECONNECT) {
        st.reconnects++;
      } else {
        st.roams++;
        if (e.kind === RoamKind.L3) {
          st.l3++;
        }
        rssiSum += e.fromRssi;
        gainSum += e.toRssi - e.fromRssi;
      }
      if (e.pingPong) {
        st.pingPong++;
      }
      if (e.evaluated && e.interruptionMs >= 0) {
        intSum += e.interruptionMs;
        intCount++;
        st.maxInterruption = Math.max(st.maxInterruption, e.interruptionMs);
      }
    }
    if (st.roams > 0) {
      st.avgTriggerRssi = Math.round(rssiSum / st.roams);
      st.avgGain = Math.round(gainSum / st.roams);
    }
    if (intCount > 0) {
      st.avgInterruption = Math.round(intSum / intCount);
    }
    st.bssidCount = bssids.size;
    return st;
  }

  static csvCell(s: string): string {
    return /[",\n]/.test(s) ? `"${s.replace(/"/g, '""')}"` : s;
  }

  static kindText(k: RoamKind): string {
    switch (k) {
      case RoamKind.L2: return T('漫游', 'Roam');
      case RoamKind.L3: return T('漫游·IP变化', 'Roam · new IP');
      case RoamKind.RECONNECT: return T('断线重连', 'Reconnect');
      default: return T('切换网络', 'Network change');
    }
  }

  static kindColor(k: RoamKind): string {
    switch (k) {
      case RoamKind.L2: return '#1E9E5A';
      case RoamKind.L3: return '#E68A00';
      case RoamKind.RECONNECT: return '#D93026';
      default: return '#8A8F99';
    }
  }
}

/** 全局单例，各页签共享 */
export const monitor: RoamMonitor = new RoamMonitor();
