/** 某一时刻的 Wi-Fi 连接快照 */
export interface WifiSnapshot {
  time: number;
  wifiOn: boolean;
  connected: boolean;
  ssid: string;
  bssid: string;
  rssi: number;
  level: number;          // 0~4 格
  frequency: number;
  channel: number;
  band: string;           // 2.4G / 5G / 6G
  width: string;          // 20MHz / 40MHz ...
  standard: string;       // Wi-Fi 6 (ax) ...
  linkSpeed: number;      // Mbps (Tx)
  rxSpeed: number;        // Mbps (Rx)
  ip: string;
  gateway: string;
  netmask: string;
  dns: string;
}

/** 漫游事件类型 */
export enum RoamKind {
  L2 = 0,          // 同 SSID 切换 AP，IP 不变（正常二层漫游）
  L3 = 1,          // 同 SSID 切换 AP，IP 变化（三层漫游，现有连接会断）
  RECONNECT = 2,   // 先断开再连上（漫游失败/粘滞后掉线）
  SWITCH = 3       // 换到了另一个 SSID（不算漫游）
}

export interface RoamEvent {
  id: number;
  time: number;            // 检测到新 AP 的时间
  kind: RoamKind;
  location: string;        // 用户打的位置标记
  fromSsid: string;
  toSsid: string;
  fromBssid: string;
  toBssid: string;
  fromRssi: number;        // 切换前最后一次 RSSI（触发漫游时的信号）
  toRssi: number;
  fromChannel: number;
  toChannel: number;
  fromBand: string;
  toBand: string;
  fromIp: string;
  toIp: string;
  ipChanged: boolean;
  gapMs: number;           // 轮询观测到的 Wi-Fi 断开时长（仅断线重连时 > 0）
  sameApRadio: boolean;    // BSSID 前 5 字节相同 → 疑似同一台 AP 的不同射频（频段引导）
  pingPong: boolean;       // 10 秒内在两个 AP 间来回切换
  evaluated: boolean;      // 是否已完成中断时长评估
  interruptionMs: number;  // 探测到的业务中断时长，-1 表示未测
  lostProbes: number;
  totalProbes: number;
}

export interface ProbeSample {
  time: number;
  ok: boolean;
  rtt: number;
}

export interface RssiSample {
  time: number;
  rssi: number;
  bssid: string;
}

export interface ChartData {
  rssi: number[];
  marks: number[];         // 发生 BSSID 切换的采样下标
}

/** 扫描到的 AP */
export interface ApInfo {
  ssid: string;
  bssid: string;
  rssi: number;
  frequency: number;
  channel: number;
  band: string;
  width: string;
  widthMhz: number;        // 20 / 40 / 80 / 160
  gen: number;             // Wi-Fi 代际：7 / 6 / 5 / 4，0 表示更老或未知
  security: string;
  k: boolean;              // 802.11k 邻居报告
  v: boolean;              // 802.11v BSS 切换管理
  r: boolean;              // 802.11r 快速漫游 (FT)
  isCurrent: boolean;
}

export interface RoamStats {
  roams: number;
  l3: number;
  reconnects: number;
  switches: number;
  pingPong: number;
  avgTriggerRssi: number;
  avgGain: number;
  avgInterruption: number;
  maxInterruption: number;
  bssidCount: number;
}

/** 公网 IP 及归属地 */
export interface PublicIpInfo {
  ip: string;
  version: string;
  country: string;
  countryCode: string;
  region: string;
  city: string;
  isp: string;
  asn: string;
  timezone: string;
  source: string;
}
