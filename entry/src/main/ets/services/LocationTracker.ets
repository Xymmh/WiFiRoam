import { geoLocationManager } from '@kit.LocationKit';

/**
 * 持续定位（GNSS + 网络融合），监测期间每秒一次。
 * 只保存最近一次定位结果，由采集方判断是否新鲜、是否够准。
 */
export class LocationTracker {
  last: geoLocationManager.Location | null = null;
  private active: boolean = false;
  private cb: (loc: geoLocationManager.Location) => void = (loc: geoLocationManager.Location) => {
    this.last = loc;
  };

  start(): void {
    if (this.active) {
      return;
    }
    const req: geoLocationManager.ContinuousLocationRequest = {
      interval: 1,
      locationScenario: geoLocationManager.UserActivityScenario.NAVIGATION
    };
    try {
      geoLocationManager.on('locationChange', req, this.cb);
      this.active = true;
    } catch (e) {
      // 没有位置权限或定位开关关闭：地图功能不可用，但漫游监测照常
      this.active = false;
    }
  }

  stop(): void {
    if (!this.active) {
      return;
    }
    try {
      geoLocationManager.off('locationChange', this.cb);
    } catch (e) {
      // 忽略
    }
    this.active = false;
  }

  /** 最近 maxAgeMs 内、精度不差于 maxAcc 米的定位；否则返回 null */
  fresh(maxAgeMs: number, maxAcc: number): geoLocationManager.Location | null {
    const l = this.last;
    if (l === null || Date.now() - l.timeStamp > maxAgeMs || l.accuracy > maxAcc) {
      return null;
    }
    return l;
  }

  /** 尽量拿一个已知位置（用于地图初始视角） */
  static lastKnown(): geoLocationManager.Location | null {
    try {
      return geoLocationManager.getLastLocation();
    } catch (e) {
      return null;
    }
  }
}

/** 两点间距离（米），短距离用等距矩形近似足够 */
export function distanceM(lat1: number, lon1: number, lat2: number, lon2: number): number {
  const k = Math.PI / 180;
  const x = (lon2 - lon1) * k * Math.cos((lat1 + lat2) / 2 * k);
  const y = (lat2 - lat1) * k;
  return Math.sqrt(x * x + y * y) * 6371000;
}
