import { RoamEvent } from './Types';

/** 一个带位置的信号采样点（坐标为 WGS84，显示时再按地图数据所用坐标系纠偏） */
export interface SurveyPoint {
  t: number;
  lat: number;
  lon: number;
  acc: number;       // 定位精度（米）
  rssi: number;
  bssid: string;
  ssid: string;
  band: string;
  ch: number;
}

/** 发生 AP 切换的位置 */
export interface SurveyRoam {
  id: number;          // 对应 RoamEvent.id
  t: number;
  lat: number;
  lon: number;
  kind: number;        // RoamKind
  fromBssid: string;
  toBssid: string;
  fromRssi: number;
  toRssi: number;
  interruptionMs: number;   // -1 表示未测
}

/** 一次勘测 = 一次“开始监测 → 停止”期间的轨迹 */
export interface Survey {
  id: string;
  start: number;
  end: number;
  ssid: string;
  points: SurveyPoint[];
  roams: SurveyRoam[];
  events: RoamEvent[];     // 本次监测的全部切换事件（含无定位的）
}

export interface SurveyMeta {
  id: string;
  start: number;
  end: number;
  ssid: string;
  pointCount: number;
  roamCount: number;
  eventCount: number;
  maxInterruptionMs: number;
}
