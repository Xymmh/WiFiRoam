import { wifiManager } from '@kit.ConnectivityKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { ApInfo, WifiSnapshot } from '../model/Types';
import { T } from '../utils/I18n';

/** Wi-Fi 信息读取与解析 */
export class WifiService {
  static empty(): WifiSnapshot {
    return {
      time: Date.now(), wifiOn: false, connected: false,
      ssid: '', bssid: '', rssi: 0, level: 0, frequency: 0, channel: 0,
      band: '', width: '', standard: '', linkSpeed: 0, rxSpeed: 0,
      ip: '', gateway: '', netmask: '', dns: ''
    };
  }

  static async snapshot(): Promise<WifiSnapshot> {
    const s = WifiService.empty();
    try {
      s.wifiOn = wifiManager.isWifiActive();
      if (!s.wifiOn || !wifiManager.isConnected()) {
        return s;
      }
      const li = await wifiManager.getLinkedInfo();
      if (!li.bssid) {
        return s;
      }
      s.connected = true;
      s.ssid = WifiService.cleanSsid(li.ssid);
      s.bssid = li.bssid.toLowerCase();
      s.rssi = li.rssi;
      s.frequency = li.frequency;
      s.channel = WifiService.freqToChannel(li.frequency);
      s.band = WifiService.bandOf(li.frequency);
      s.width = WifiService.widthText(li.channelWidth as number);
      s.standard = WifiService.standardText(li.wifiStandard as number);
      s.linkSpeed = li.linkSpeed;
      s.rxSpeed = li.rxLinkSpeed;
      try {
        s.level = wifiManager.getSignalLevel(li.rssi, li.band);
      } catch (e) {
        s.level = 0;
      }
      try {
        const ip = wifiManager.getIpInfo();
        s.ip = WifiService.intToIp(ip.ipAddress);
        s.gateway = WifiService.intToIp(ip.gateway);
        s.netmask = WifiService.intToIp(ip.netmask);
        s.dns = [WifiService.intToIp(ip.primaryDns), WifiService.intToIp(ip.secondDns)]
          .filter((x: string) => x.length > 0 && x !== '0.0.0.0').join(', ');
      } catch (e) {
        // IP 可能还在获取中
      }
    } catch (e) {
      hilog.warn(0x0000, 'WifiService', 'snapshot failed: %{public}s', (e as Error).message);
    }
    return s;
  }

  /** 读取系统最近一次扫描结果（普通应用无法主动触发扫描，系统会定期扫描） */
  static scanAps(currentBssid: string): ApInfo[] {
    const result: ApInfo[] = [];
    try {
      const list = wifiManager.getScanInfoList();
      for (const it of list) {
        const caps = WifiService.parseRoamCaps(it.infoElems);
        result.push({
          ssid: WifiService.cleanSsid(it.ssid),
          bssid: it.bssid.toLowerCase(),
          rssi: it.rssi,
          frequency: it.frequency,
          channel: WifiService.freqToChannel(it.frequency),
          band: WifiService.bandOf(it.frequency),
          width: WifiService.widthText(it.channelWidth as number),
          widthMhz: WifiService.widthMhz(it.channelWidth as number),
          gen: WifiService.parseGen(it.infoElems, it.supportedWifiCategory as number),
          security: WifiService.securityText(it.securityType as number),
          k: caps[0],
          v: caps[1],
          r: caps[2],
          isCurrent: it.bssid.toLowerCase() === currentBssid
        });
      }
    } catch (e) {
      hilog.warn(0x0000, 'WifiService', 'scan failed: %{public}s', (e as Error).message);
    }
    result.sort((a: ApInfo, b: ApInfo) => b.rssi - a.rssi);
    return result;
  }

  /**
   * 从 Beacon/Probe Response 的信息元素中识别漫游协议支持：
   *  - EID 70  RM Enabled Capabilities → 802.11k
   *  - EID 127 Extended Capabilities 第 19 位 (BSS Transition) → 802.11v
   *  - EID 54  Mobility Domain → 802.11r
   * 返回 [k, v, r]
   */
  static parseRoamCaps(elems: wifiManager.WifiInfoElem[] | undefined): boolean[] {
    let k = false;
    let v = false;
    let r = false;
    if (elems) {
      for (const e of elems) {
        if (e.eid === 70) {
          k = true;
        } else if (e.eid === 54) {
          r = true;
        } else if (e.eid === 127 && e.content.length > 2 && (e.content[2] & 0x08) !== 0) {
          v = true;
        }
      }
    }
    return [k, v, r];
  }

  /**
   * 从信息元素推断 AP 支持的最高 Wi-Fi 代际：
   *  - EID 45  HT Capabilities              → Wi-Fi 4 (802.11n)
   *  - EID 191 VHT Capabilities             → Wi-Fi 5 (802.11ac)
   *  - EID 255 扩展 ID 35  HE Capabilities  → Wi-Fi 6 (802.11ax)
   *  - EID 255 扩展 ID 108 EHT Capabilities → Wi-Fi 7 (802.11be)
   * 同时参考系统给出的 supportedWifiCategory（2/3 = Wi-Fi 6，4/5 = Wi-Fi 7），取较高者。
   */
  static parseGen(elems: wifiManager.WifiInfoElem[] | undefined, category: number | undefined): number {
    let gen = 0;
    if (elems) {
      for (const e of elems) {
        if (e.eid === 45) {
          gen = Math.max(gen, 4);
        } else if (e.eid === 191) {
          gen = Math.max(gen, 5);
        } else if (e.eid === 255 && e.content.length > 0) {
          if (e.content[0] === 108) {
            gen = Math.max(gen, 7);
          } else if (e.content[0] === 35) {
            gen = Math.max(gen, 6);
          }
        }
      }
    }
    if (category === 4 || category === 5) {
      gen = Math.max(gen, 7);
    } else if (category === 2 || category === 3) {
      gen = Math.max(gen, 6);
    }
    return gen;
  }

  static widthMhz(w: number): number {
    switch (w) {
      case 0: return 20;
      case 1: return 40;
      case 2: return 80;
      case 3:
      case 4: return 160;
      default: return 20;
    }
  }

  /** 按代际分组（新→旧），组内先频宽（宽→窄），再信号（强→弱） */
  static sortByGeneration(list: ApInfo[]): ApInfo[] {
    return list.slice().sort((a: ApInfo, b: ApInfo) => {
      if (a.gen !== b.gen) {
        return b.gen - a.gen;
      }
      if (a.widthMhz !== b.widthMhz) {
        return b.widthMhz - a.widthMhz;
      }
      return b.rssi - a.rssi;
    });
  }

  static genText(gen: number): string {
    return gen >= 4 ? `Wi-Fi ${gen}` : T('其他', 'Other');
  }

  static genColor(gen: number): string {
    switch (gen) {
      case 7: return '#7C3AED';
      case 6: return '#0006CF';
      case 5: return '#0891B2';
      case 4: return '#16A34A';
      default: return '#6B7280';
    }
  }

  static cleanSsid(ssid: string): string {
    if (ssid.length >= 2 && ssid.startsWith('"') && ssid.endsWith('"')) {
      return ssid.substring(1, ssid.length - 1);
    }
    return ssid;
  }

  static intToIp(n: number): string {
    if (!n) {
      return '';
    }
    return `${(n >>> 24) & 255}.${(n >>> 16) & 255}.${(n >>> 8) & 255}.${n & 255}`;
  }

  static freqToChannel(f: number): number {
    if (f === 2484) {
      return 14;
    }
    if (f >= 2412 && f < 2484) {
      return Math.round((f - 2407) / 5);
    }
    if (f >= 5955 && f <= 7115) {
      return Math.round((f - 5950) / 5);
    }
    if (f >= 5000 && f < 5925) {
      return Math.round((f - 5000) / 5);
    }
    return 0;
  }

  static bandOf(f: number): string {
    if (f >= 2400 && f < 2500) {
      return '2.4G';
    }
    if (f >= 5925) {
      return '6G';
    }
    if (f >= 4900) {
      return '5G';
    }
    return '';
  }

  static widthText(w: number): string {
    const names = ['20MHz', '40MHz', '80MHz', '160MHz', '80+80MHz'];
    return w >= 0 && w < names.length ? names[w] : '';
  }

  static standardText(s: number): string {
    switch (s) {
      case 1: return '802.11a';
      case 2: return '802.11b';
      case 3: return '802.11g';
      case 4: return 'Wi-Fi 4 (n)';
      case 5: return 'Wi-Fi 5 (ac)';
      case 6: return 'Wi-Fi 6 (ax)';
      case 7: return '802.11ad';
      default: return '';
    }
  }

  static securityText(t: number): string {
    switch (t) {
      case 1: return T('开放', 'Open');
      case 2: return 'WEP';
      case 3: return T('WPA/WPA2-个人', 'WPA/WPA2-Personal');
      case 4: return T('WPA3-个人', 'WPA3-Personal');
      case 5: return T('WPA2/3-企业', 'WPA2/3-Enterprise');
      case 6: return T('WPA3-企业192', 'WPA3-Enterprise 192');
      case 7: return 'OWE';
      case 8: return T('WAPI证书', 'WAPI-Cert');
      case 9: return 'WAPI-PSK';
      default: return '';
    }
  }

  /** BSSID 前 5 字节相同 → 很可能是同一台 AP 的不同射频 */
  static sameRadioGroup(a: string, b: string): boolean {
    return a.length >= 14 && b.length >= 14 && a.substring(0, 14) === b.substring(0, 14);
  }
}
