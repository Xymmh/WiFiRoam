import { abilityAccessCtrl, Permissions } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';

/** 申请位置权限（部分系统版本读取 BSSID / 扫描结果需要） */
export async function requestLocation(ctx: Context): Promise<boolean> {
  const perms: Permissions[] = ['ohos.permission.APPROXIMATELY_LOCATION', 'ohos.permission.LOCATION'];
  try {
    const res = await abilityAccessCtrl.createAtManager().requestPermissionsFromUser(ctx, perms);
    return res.authResults.every((x: number) => x === 0);
  } catch (e) {
    return false;
  }
}

/** 监测期间保持屏幕常亮，避免熄屏后被系统挂起 */
export async function keepScreenOn(ctx: Context, on: boolean): Promise<void> {
  try {
    const w = await window.getLastWindow(ctx);
    await w.setWindowKeepScreenOn(on);
  } catch (e) {
    // 忽略
  }
}

function pad(n: number, w: number): string {
  let s = `${n}`;
  while (s.length < w) {
    s = '0' + s;
  }
  return s;
}

export function fmtTime(ms: number): string {
  const d = new Date(ms);
  return `${pad(d.getHours(), 2)}:${pad(d.getMinutes(), 2)}:${pad(d.getSeconds(), 2)}`;
}

export function fmtDuration(ms: number): string {
  const s = Math.floor(ms / 1000);
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const sec = s % 60;
  return h > 0 ? `${h}:${pad(m, 2)}:${pad(sec, 2)}` : `${pad(m, 2)}:${pad(sec, 2)}`;
}

/** 按常见企业 WLAN 经验给 RSSI 打分 */
export function rssiColor(rssi: number): string {
  if (rssi >= -60) {
    return '#1E9E5A';
  }
  if (rssi >= -67) {
    return '#65A30D';
  }
  if (rssi >= -75) {
    return '#E68A00';
  }
  return '#D93026';
}

/** ISO 国家码 → 国旗 emoji（区域指示符号），无效时返回地球图标 */
export function flagEmoji(cc: string): string {
  const u = cc.trim().toUpperCase();
  if (!/^[A-Z]{2}$/.test(u)) {
    return '🌐';
  }
  return String.fromCodePoint(0x1F1E6 + u.charCodeAt(0) - 65, 0x1F1E6 + u.charCodeAt(1) - 65);
}
