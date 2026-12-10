import { http } from '@kit.NetworkKit';
import { PublicIpInfo } from '../model/Types';
import { T } from '../utils/I18n';

interface IpWhoConnection {
  asn?: number;
  org?: string;
  isp?: string;
}

interface IpWhoTimezone {
  id?: string;
}

/** https://ipwho.is 返回结构（仅取用到的字段） */
interface IpWhoResp {
  success?: boolean;
  message?: string;
  ip?: string;
  type?: string;
  country?: string;
  country_code?: string;
  region?: string;
  city?: string;
  connection?: IpWhoConnection;
  timezone?: IpWhoTimezone;
}

/** https://ipapi.co/json 返回结构（备用源） */
interface IpApiResp {
  error?: boolean;
  reason?: string;
  ip?: string;
  version?: string;
  country_name?: string;
  country_code?: string;
  region?: string;
  city?: string;
  org?: string;
  asn?: string;
  timezone?: string;
}

/**
 * 公网 IP 检测与 IP 归属地查询。
 * 主数据源 ipwho.is，失败时回退 ipapi.co。两者均为免费第三方服务，有频率限制，
 * 正式上线建议换成自建或付费的 IP 库服务。
 */
export class IpService {
  /** 查询本机公网出口 IP */
  static async lookupSelf(): Promise<PublicIpInfo> {
    try {
      return await IpService.fromIpWho('https://ipwho.is/');
    } catch (e) {
      return await IpService.fromIpApi('https://ipapi.co/json/');
    }
  }

  /** 查询任意 IP 的归属地 */
  static async lookup(ip: string): Promise<PublicIpInfo> {
    const q = encodeURIComponent(ip.trim());
    try {
      return await IpService.fromIpWho(`https://ipwho.is/${q}`);
    } catch (e) {
      return await IpService.fromIpApi(`https://ipapi.co/${q}/json/`);
    }
  }

  /** 获取本机公网 IPv4（api.ipify.org 只走 IPv4） */
  static async fetchIpv4(): Promise<string> {
    const t = (await IpService.getText('https://api.ipify.org')).trim();
    if (t.indexOf('.') < 0 || !IpService.isValidIp(t)) {
      throw new Error(T('无 IPv4 出口', 'No IPv4 route'));
    }
    return t;
  }

  /** 获取本机公网 IPv6（api6.ipify.org 只走 IPv6），无 IPv6 出口时抛错 */
  static async fetchIpv6(): Promise<string> {
    const t = (await IpService.getText('https://api6.ipify.org')).trim();
    if (t.indexOf(':') < 0 || !IpService.isValidIp(t)) {
      throw new Error(T('无 IPv6 出口', 'No IPv6 route'));
    }
    return t;
  }

  /** 简单校验 IPv4 / IPv6 格式 */
  static isValidIp(ip: string): boolean {
    const s = ip.trim();
    const v4 = /^((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)$/;
    if (v4.test(s)) {
      return true;
    }
    return /^[0-9a-fA-F:]+$/.test(s) && s.indexOf(':') >= 0 && s.length >= 2;
  }

  private static async getText(url: string): Promise<string> {
    const req = http.createHttp();
    try {
      const resp = await req.request(url, {
        method: http.RequestMethod.GET,
        connectTimeout: 8000,
        readTimeout: 8000,
        expectDataType: http.HttpDataType.STRING
      });
      if (resp.responseCode !== 200) {
        throw new Error(`HTTP ${resp.responseCode}`);
      }
      return resp.result as string;
    } finally {
      req.destroy();
    }
  }

  private static async fromIpWho(url: string): Promise<PublicIpInfo> {
    const r = JSON.parse(await IpService.getText(url)) as IpWhoResp;
    if (r.success === false || !r.ip) {
      throw new Error(r.message ?? T('ipwho.is 查询失败', 'ipwho.is lookup failed'));
    }
    const conn = r.connection;
    return {
      ip: r.ip,
      version: r.type ?? (r.ip.indexOf(':') >= 0 ? 'IPv6' : 'IPv4'),
      country: r.country ?? '',
      countryCode: (r.country_code ?? '').toLowerCase(),
      region: r.region ?? '',
      city: r.city ?? '',
      isp: conn?.isp ?? conn?.org ?? '',
      asn: conn?.asn !== undefined ? `AS${conn.asn}` : '',
      timezone: r.timezone?.id ?? '',
      source: 'ipwho.is'
    };
  }

  private static async fromIpApi(url: string): Promise<PublicIpInfo> {
    const r = JSON.parse(await IpService.getText(url)) as IpApiResp;
    if (r.error === true || !r.ip) {
      throw new Error(r.reason ?? T('ipapi.co 查询失败', 'ipapi.co lookup failed'));
    }
    return {
      ip: r.ip,
      version: r.version ?? (r.ip.indexOf(':') >= 0 ? 'IPv6' : 'IPv4'),
      country: r.country_name ?? '',
      countryCode: (r.country_code ?? '').toLowerCase(),
      region: r.region ?? '',
      city: r.city ?? '',
      isp: r.org ?? '',
      asn: r.asn ?? '',
      timezone: r.timezone ?? '',
      source: 'ipapi.co'
    };
  }
}
