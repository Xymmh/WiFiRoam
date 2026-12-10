import { socket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { ProbeSample } from '../model/Types';
import { T } from '../utils/I18n';

function sleep(ms: number): Promise<void> {
  return new Promise<void>((resolve) => {
    setTimeout(resolve, ms);
  });
}

/** 对方返回 RST（端口未开放）也说明链路是通的 */
const ECONNREFUSED = 2301111;

/**
 * 连通性探测：每 intervalMs 发起一次 TCP 连接，用于测量漫游瞬间的业务中断时长。
 * 默认目标是当前网关的 80 端口（target 为空时），网关丢弃探测包时请改成内网服务器 IP:端口。
 */
export class Prober {
  target: string = '';        // "IP:端口"，空 = 自动使用网关
  gateway: string = '';
  intervalMs: number = 500;
  timeoutMs: number = 1000;
  samples: ProbeSample[] = [];
  private running: boolean = false;

  isRunning(): boolean {
    return this.running;
  }

  start(): void {
    if (this.running) {
      return;
    }
    this.running = true;
    this.loop();
  }

  stop(): void {
    this.running = false;
  }

  describeTarget(): string {
    if (this.target.length > 0) {
      return this.target;
    }
    return this.gateway.length > 0 ? `${T('网关', 'Gateway')} ${this.gateway}:80` : T('网关（未获取）', 'Gateway (unknown)');
  }

  /** 最近 windowMs 内的丢包率与平均时延 */
  recent(windowMs: number): number[] {
    const since = Date.now() - windowMs;
    let total = 0;
    let lost = 0;
    let rttSum = 0;
    for (const s of this.samples) {
      if (s.time < since) {
        continue;
      }
      total++;
      if (s.ok) {
        rttSum += s.rtt;
      } else {
        lost++;
      }
    }
    const ok = total - lost;
    return [total, lost, ok > 0 ? Math.round(rttSum / ok) : -1];
  }

  private async loop(): Promise<void> {
    while (this.running) {
      const t0 = Date.now();
      const s = await this.probeOnce();
      if (s) {
        this.samples.push(s);
        if (this.samples.length > 2400) {
          this.samples.splice(0, this.samples.length - 2400);
        }
      }
      const wait = this.intervalMs - (Date.now() - t0);
      if (wait > 0) {
        await sleep(wait);
      }
    }
  }

  private resolve(): string[] {
    let t = this.target.trim();
    if (t.length === 0) {
      if (this.gateway.length === 0) {
        return [];
      }
      t = `${this.gateway}:80`;
    }
    const idx = t.lastIndexOf(':');
    if (idx <= 0) {
      return [t, '80'];
    }
    let host = t.substring(0, idx);
    if (host.startsWith('[') && host.endsWith(']')) {
      host = host.substring(1, host.length - 1);
    }
    return [host, t.substring(idx + 1)];
  }

  private async probeOnce(): Promise<ProbeSample | null> {
    const hp = this.resolve();
    if (hp.length < 2) {
      return null;
    }
    const host = hp[0];
    const port = parseInt(hp[1]);
    const t0 = Date.now();
    const tcp = socket.constructTCPSocketInstance();
    let ok = false;
    try {
      await tcp.connect({
        address: { address: host, port: isNaN(port) ? 80 : port, family: host.indexOf(':') >= 0 ? 2 : 1 },
        timeout: this.timeoutMs
      });
      ok = true;
    } catch (e) {
      ok = (e as BusinessError).code === ECONNREFUSED;
    } finally {
      tcp.close().catch(() => {});
    }
    return { time: t0, ok: ok, rtt: ok ? Date.now() - t0 : -1 };
  }
}
