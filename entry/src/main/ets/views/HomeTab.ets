import { monitor } from '../services/RoamMonitor';
import { WifiService } from '../services/WifiService';
import { IpService } from '../services/IpService';
import { ApInfo, ChartData, PublicIpInfo, RssiSample, WifiSnapshot } from '../model/Types';
import { GenBadge, InfoRow, SectionCard, Tag } from '../components/Widgets';
import { RssiChart } from '../components/RssiChart';
import { GripWatcher } from '../utils/Grip';
import { flagEmoji, fmtDuration, keepScreenOn, requestLocation, rssiColor } from '../utils/Platform';
import { T, plural } from '../utils/I18n';

/** 附近 AP 列表中的一行：分组标题或 AP */
interface ApRow {
  key: string;
  header: boolean;
  gen: number;
  count: number;
  ap: ApInfo | null;
}

@Component
export struct HomeTab {
  // 公网 IP
  @State pub: PublicIpInfo | null = null;
  @State pubLoading: boolean = false;
  @State pubError: string = '';
  @State pubV6: string = '';
  @State pubV6Checked: boolean = false;
  // 监测
  @State running: boolean = false;
  @State elapsed: string = '';
  @State eventCount: number = 0;
  @State probeText: string = '';
  // 当前连接
  @State snap: WifiSnapshot = WifiService.empty();
  @State stay: string = '';
  @State caps: boolean[] = [false, false, false];
  @State curGen: number = 0;          // 当前 AP 的 Wi-Fi 代际（来自扫描结果，能识别 Wi-Fi 7）
  @State sticky: string = '';
  @State chart: ChartData = { rssi: [], marks: [] };
  // 附近 AP
  @State apRows: ApRow[] = [];
  @State apTotal: number = 0;
  @State apOnlyCurrent: boolean = true;
  // 悬浮按钮跟随握持手：左手握持放左下角，否则右下角
  @State fabLeft: boolean = false;
  @State fabPressed: boolean = false;
  // 打卡卡片在页面级（Index）以浮层显示，这样背后的页面能透出来
  @Consume('shareOpen') shareOpen: boolean;
  @Consume('sharePub') sharePub: PublicIpInfo | null;
  @Consume('shareV6') shareV6: string;
  @Consume('shareSsid') shareSsid: string;
  @State fabFlips: number = 0;
  @State haloOn: boolean = false;
  private grip: GripWatcher = new GripWatcher((left: boolean) => {
    this.fabLeft = left;
  });

  private permAsked: boolean = false;
  private capsBssid: string = '';
  private lastNetKey: string = '';
  private ipTimer: number = -1;
  private lastIpAt: number = 0;          // 上次查询公网 IP 的时间（限频）
  private lastEventCount: number = -1;
  private apTimer: number = -1;
  private listener: () => void = () => {
    this.sync();
  };

  aboutToAppear(): void {
    monitor.addListener(this.listener);
    monitor.refreshOnce().then(() => {
      this.refreshAps();
    });
    this.refreshIp();
    this.grip.start();
    // 附近 AP 每 5 秒刷新一次；未监测时顺便刷新当前连接
    this.apTimer = setInterval(() => {
      if (!monitor.running) {
        monitor.refreshOnce();
      }
      this.refreshAps();
    }, 5000);
  }

  aboutToDisappear(): void {
    monitor.removeListener(this.listener);
    this.grip.stop();
    clearInterval(this.apTimer);
    clearTimeout(this.ipTimer);
  }

  private sync(): void {
    const now = Date.now();
    this.snap = monitor.current;
    this.running = monitor.running;
    this.elapsed = monitor.running ? fmtDuration(now - monitor.startTime) : '';
    this.eventCount = monitor.events.length;
    this.stay = monitor.apSince > 0 && this.snap.connected ? fmtDuration(now - monitor.apSince) : '';
    this.sticky = monitor.stickyHint;

    const rs: number[] = [];
    const marks: number[] = [];
    const samples: RssiSample[] = monitor.rssi.slice(-240);
    for (let i = 0; i < samples.length; i++) {
      rs.push(samples[i].rssi);
      if (i > 0 && samples[i].bssid !== samples[i - 1].bssid) {
        marks.push(i);
      }
    }
    this.chart = { rssi: rs, marks: marks };

    const r = monitor.prober.recent(30000);
    this.probeText = r[0] > 0 ?
      `${T('丢包', 'Loss')} ${Math.round(r[1] * 100 / r[0])}%  ·  ${T('时延', 'RTT')} ${r[2] >= 0 ? r[2] + ' ms' : '—'}` : '';

    if (this.snap.connected && this.snap.bssid !== this.capsBssid) {
      this.capsBssid = this.snap.bssid;
      const ap = WifiService.scanAps(this.snap.bssid).find((a: ApInfo) => a.isCurrent);
      this.caps = ap ? [ap.k, ap.v, ap.r] : [false, false, false];
      this.curGen = ap ? ap.gen : 0;
    }

    // 网络变化（换 SSID 或 IP 变化）时重新查询公网 IP
    const key = this.snap.connected ? `${this.snap.ssid}|${this.snap.ip}` : 'none';
    if (this.lastNetKey.length > 0 && key !== this.lastNetKey) {
      this.scheduleIp(2000);
    }
    this.lastNetKey = key;

    // 漫游后静默复查公网 IP（出口可能随 AP / VLAN 变化），限频避免超出接口调用上限
    if (this.lastEventCount >= 0 && this.eventCount > this.lastEventCount) {
      this.scheduleIp(3000);
    }
    this.lastEventCount = this.eventCount;
  }

  /** 至少间隔 60 秒查询一次；间隔不够就顺延到允许的时间点 */
  private scheduleIp(delayMs: number): void {
    const wait = Math.max(delayMs, this.lastIpAt + 60000 - Date.now());
    clearTimeout(this.ipTimer);
    this.ipTimer = setTimeout(() => this.refreshIp(), wait);
  }

  private async refreshIp(): Promise<void> {
    if (this.pubLoading) {
      return;
    }
    this.pubLoading = true;
    this.lastIpAt = Date.now();
    try {
      // 分别探测 IPv4 / IPv6 出口：大字显示 IPv4，IPv6 单独一行（没有则显示“不支持”）
      const v4p = IpService.fetchIpv4().catch((): string => '');
      const v6p = IpService.fetchIpv6().catch((): string => '');
      const v4 = await v4p;
      const v6 = await v6p;
      // 出口 IPv4 没变就不再查归属地（归属地接口有调用次数限制）
      if (!(v4.length > 0 && this.pub !== null && this.pub.ip === v4)) {
        this.pub = v4.length > 0 ? await IpService.lookup(v4) : await IpService.lookupSelf();
      }
      this.pubV6 = v6;
      this.pubV6Checked = true;
      this.pubError = '';
    } catch (e) {
      this.pubError = T('公网 IP 查询失败，网络变化后自动重试', 'Public IP lookup failed. Retrying when the network changes.');
    } finally {
      this.pubLoading = false;
    }
  }

  private refreshAps(): void {
    const list = WifiService.sortByGeneration(
      WifiService.scanAps(monitor.current.bssid).filter((a: ApInfo) => a.ssid.length > 0 &&
        (!this.apOnlyCurrent || (monitor.current.connected && a.ssid === monitor.current.ssid))));
    const rows: ApRow[] = [];
    let i = 0;
    while (i < list.length) {
      const gen = list[i].gen;
      let j = i;
      while (j < list.length && list[j].gen === gen) {
        j++;
      }
      rows.push({ key: `h${gen}-${j - i}`, header: true, gen: gen, count: j - i, ap: null });
      for (let k = i; k < j; k++) {
        const a = list[k];
        rows.push({ key: `${a.bssid}-${a.rssi}-${a.isCurrent}`, header: false, gen: gen, count: 0, ap: a });
      }
      i = j;
    }
    this.apRows = rows;
    this.apTotal = list.length;
  }

  private async toggle(): Promise<void> {
    const ctx = this.getUIContext().getHostContext() as Context;
    if (monitor.running) {
      monitor.stop();
      keepScreenOn(ctx, false);
      return;
    }
    if (!this.permAsked) {
      this.permAsked = true;
      await requestLocation(ctx);
    }
    monitor.start();
    keepScreenOn(ctx, true);
  }

  private location(): string {
    const p = this.pub;
    if (!p) {
      return '';
    }
    return [p.country, p.region, p.city]
      .filter((s: string, idx: number, arr: string[]) => s.length > 0 && arr.indexOf(s) === idx)
      .join(' · ');
  }

  // ───────────────────────── 公网 IP 卡片 ─────────────────────────
  private ipMeta(): string {
    if (this.pubError.length > 0) {
      return this.pubError;
    }
    const p = this.pub;
    if (!p) {
      return this.pubLoading ? T('正在查询归属地…', 'Looking up location…') : '';
    }
    const parts: string[] = [];
    const loc = this.location();
    if (loc.length > 0) {
      parts.push(loc);
    }
    if (p.isp.length > 0) {
      parts.push(p.isp);
    }
    return parts.join('  |  ');
  }

  private openShare(): void {
    if (this.pubError.length > 0 || this.pub === null) {
      this.refreshIp();   // 查询失败时点卡片可手动重试
      return;
    }
    this.sharePub = this.pub;
    this.shareV6 = this.pubV6;
    this.shareSsid = this.snap.connected ? this.snap.ssid : '';
    this.getUIContext().animateTo({ duration: 200 }, () => {
      this.shareOpen = true;   // 打开横屏打卡卡片
    });
  }

  /** IP 卡片右上角的入口提示：点卡片生成打卡卡片 */
  @Builder
  ShareHint() {
    Row({ space: 3 }) {
      SymbolGlyph($r('sys.symbol.share'))
        .fontSize(10)
        .fontColor([Color.White])
      Text(T('打卡', 'Check-in'))
        .fontSize(10)
        .fontWeight(FontWeight.Medium)
        .fontColor(Color.White)
    }
    .padding({ left: 7, right: 8, top: 3, bottom: 3 })
    .borderRadius(10)
    .backgroundColor('#2EFFFFFF')
    .border({ width: 0.5, color: '#4DFFFFFF' })
    .position({ right: 4, top: -2 })   // 不参与布局，固定在卡片右上角
    .zIndex(1)   // 画在 IP 文本之上，否则可复制的 IP 文本会吞掉点击
    .onClick(() => this.openShare())
  }

  @Builder
  IpCard() {
    Column({ space: 8 }) {
      if (this.pub !== null && !this.pubLoading) {
        this.ShareHint()
      }
      Row({ space: 10 }) {
        Text(this.pub ? flagEmoji(this.pub.countryCode) : '🌐')
          .fontSize(22)
          .width(38)
          .height(38)
          .textAlign(TextAlign.Center)
          .borderRadius(19)
          .backgroundColor('#33FFFFFF')

        Column({ space: 1 }) {
          Text(this.pub?.ip ?? (this.pubLoading ? T('查询中…', 'Looking up…') : '—'))
            .fontSize(20)
            .maxFontSize(20)
            .minFontSize(13)
            .heightAdaptivePolicy(TextHeightAdaptivePolicy.MIN_FONT_SIZE_FIRST)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .maxLines(1)
            .width('100%')
            .padding({ right: 62 })   // 给右上角“打卡”提示留位置
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .copyOption(CopyOptions.LocalDevice)
          Text(this.ipMeta())
            .fontSize(11)
            .fontColor('#E6FFFFFF')
            .maxLines(1)
            .width('100%')
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)

        if (this.pubLoading) {
          LoadingProgress().width(18).height(18).color(Color.White)
        }
      }
      .width('100%')

      Row({ space: 8 }) {
        Text('IPv6')
          .fontSize(10)
          .fontWeight(FontWeight.Medium)
          .fontColor('#CCFFFFFF')
        Text(!this.pubV6Checked ? T('检测中…', 'Checking…') : (this.pubV6.length > 0 ? this.pubV6 : T('不支持', 'Not available')))
          .fontSize(10)
          .fontColor(this.pubV6.length > 0 ? '#E6FFFFFF' : '#99FFFFFF')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
          .copyOption(CopyOptions.LocalDevice)
        if ((this.pub?.asn ?? '').length > 0) {
          Text(this.pub?.asn ?? '')
            .fontSize(10)
            .fontColor('#CCFFFFFF')
        }
      }
      .width('100%')
      .padding({ top: 7 })
      .border({ width: { top: 0.5 }, color: '#40FFFFFF' })
    }
    .width('100%')
    .padding({ left: 14, right: 12, top: 12, bottom: 10 })
    .borderRadius(18)
    .linearGradient({
      angle: 135,
      colors: [['#0006CF', 0.0], ['#0006CF', 1.0]]
    })
    .shadow({ radius: 12, color: '#2E0006CF', offsetY: 4 })
    .onClick(() => this.openShare())

  }

  // ───────────────────────── 当前 Wi-Fi 卡片（顶部集成漫游监测开关） ─────────────────────────
  @Builder
  MonitorBar() {
    Row({ space: 10 }) {
      Circle()
        .width(8)
        .height(8)
        .fill(this.running ? '#16A34A' : '#9CA3AF')
      Column({ space: 1 }) {
        Text(this.running ? `${T('监测中', 'Monitoring')}  ${this.elapsed}` : T('漫游监测', 'Roam monitor'))
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor(this.running ? '#0006CF' : '#111827')
        Text(this.running ?
          `${T(`${this.eventCount} 次切换`, plural(this.eventCount, 'switch', 'switches'))}${this.probeText.length > 0 ? ' · ' + this.probeText : ''}` :
          (this.eventCount > 0 ? T(`上次记录了 ${this.eventCount} 次切换`, `Last run: ${plural(this.eventCount, 'switch', 'switches')}`) : T(`点${this.fabLeft ? '左' : '右'}下角按钮开始，走动时自动记录 AP 切换`, 'Tap ▶ and walk around to log AP switches')))
          .fontSize(11)
          .fontColor('#6B7280')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

    }
    .width('100%')
    .padding({ left: 12, right: 8, top: 8, bottom: 8 })
    .borderRadius(12)
    .backgroundColor(this.running ? '#ECEDFC' : '#F5F6F8')
    .animation({ duration: 200 })
  }

  /** 当前连接的代际：优先用扫描结果（能识别 Wi-Fi 7），否则按连接协议推断 */
  private connGen(): number {
    if (this.curGen > 0) {
      return this.curGen;
    }
    const m = this.snap.standard.match(/Wi-Fi (d)/);
    return m !== null ? Number(m[1]) : 0;
  }

  private connAmendment(): string {
    const g = this.connGen();
    return g >= 7 ? '802.11be' : (g === 6 ? '802.11ax' : (g === 5 ? '802.11ac' : (g === 4 ? '802.11n' :
      this.snap.standard)));
  }

  @Builder
  ProtocolRow() {
    Row({ space: 8 }) {
      Text(T('协议', 'Standard')).fontSize(14).fontColor('#6B7280').layoutWeight(1)
      Text(this.connAmendment()).fontSize(12).fontColor('#9CA3AF')
      GenBadge({ gen: this.connGen(), sixE: this.snap.band === '6G', big: true })
    }
    .width('100%')
    .padding({ top: 4, bottom: 4 })
  }

  @Builder
  SpeedRow() {
    Row({ space: 4 }) {
      Text(T('速率', 'Link rate')).fontSize(14).fontColor('#6B7280').layoutWeight(1)
      Text('↑').fontSize(14).fontWeight(FontWeight.Bold).fontColor('#F97316')
      Text(`${this.snap.linkSpeed}`).fontSize(14).fontColor('#111827')
      Text('/').fontSize(14).fontColor('#D1D5DB').margin({ left: 4, right: 4 })
      Text('↓').fontSize(14).fontWeight(FontWeight.Bold).fontColor('#10B981')
      Text(`${this.snap.rxSpeed}`).fontSize(14).fontColor('#111827')
      Text('Mbps').fontSize(12).fontColor('#9CA3AF').margin({ left: 2 })
    }
    .width('100%')
    .padding({ top: 3, bottom: 3 })
  }

  @Builder
  WifiCard() {
    Column({ space: 6 }) {
      this.MonitorBar()

      Row() {
        Text(this.snap.connected ? this.snap.ssid : (this.snap.wifiOn ? T('Wi-Fi 未连接', 'Wi-Fi not connected') : T('Wi-Fi 已关闭', 'Wi-Fi is off')))
          .fontSize(16)
          .fontWeight(FontWeight.Medium)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
          .layoutWeight(1)
        if (this.snap.connected) {
          Tag({ text: `${this.snap.rssi} dBm`, color: rssiColor(this.snap.rssi) })
        }
      }
      .width('100%')
      .margin({ top: 6, bottom: 2 })

      if (this.snap.connected) {
        InfoRow({ label: 'BSSID', value: this.snap.bssid })
        InfoRow({ label: T('频段/信道', 'Band / channel'), value: `${this.snap.band}  CH ${this.snap.channel}  ${this.snap.width}` })
        this.ProtocolRow()
        this.SpeedRow()
        InfoRow({ label: T('IP / 网关', 'IP / gateway'), value: `${this.snap.ip}  /  ${this.snap.gateway}` })
        InfoRow({ label: T('停留时长', 'Connected for'), value: this.stay })
        Row({ space: 6 }) {
          Text(T('漫游协议', 'Roaming')).fontSize(14).fontColor('#6B7280').layoutWeight(1)
          Tag({ text: '11k', on: this.caps[0] })
          Tag({ text: '11v', on: this.caps[1] })
          Tag({ text: '11r', on: this.caps[2] })
        }
        .width('100%')
        .padding({ top: 3 })
      } else {
        Text(T('请连接校园/办公 Wi-Fi', 'Connect to a campus or office Wi-Fi')).fontSize(14).fontColor('#6B7280')
      }
    }
    .width('100%')
    .padding(12)
    .backgroundColor(Color.White)
    .borderRadius(18)
    .alignItems(HorizontalAlign.Start)
    // 监测中：蓝色边框 + 淡蓝光晕表示激活；未监测时用透明边框占位，避免切换时内容跳动
    .border({ width: 2, color: this.running ? '#0006CF' : Color.Transparent })
    .shadow(this.running ? { radius: 14, color: '#400006CF', offsetY: 2 } :
      { radius: 0, color: Color.Transparent })
    .animation({ duration: 250, curve: Curve.EaseOut })
  }

  // ───────────────────────── 附近 AP ─────────────────────────
  @Builder
  FilterPill(label: string, onlyCurrent: boolean) {
    Text(label)
      .fontSize(12)
      .fontWeight(this.apOnlyCurrent === onlyCurrent ? FontWeight.Medium : FontWeight.Normal)
      .fontColor(this.apOnlyCurrent === onlyCurrent ? '#111827' : '#6B7280')
      .backgroundColor(this.apOnlyCurrent === onlyCurrent ? Color.White : Color.Transparent)
      .borderRadius(12)
      .padding({ left: 10, right: 10, top: 4, bottom: 4 })
      .shadow(this.apOnlyCurrent === onlyCurrent ?
        { radius: 4, color: '#1A000000', offsetY: 1 } : { radius: 0, color: Color.Transparent })
      .animation({ duration: 150 })
      .onClick(() => {
        if (this.apOnlyCurrent !== onlyCurrent) {
          this.apOnlyCurrent = onlyCurrent;
          this.refreshAps();
        }
      })
  }

  @Builder
  ApHeader(gen: number, count: number) {
    Row({ space: 8 }) {
      GenBadge({ gen: gen, big: false })
      Text(`${count}`)
        .fontSize(12)
        .fontColor('#9CA3AF')
    }
    .width('100%')
    .padding({ top: 8, bottom: 2 })
  }

  @Builder
  ApLine(a: ApInfo) {
    Row({ space: 10 }) {
      Text(`${a.rssi}`)
        .fontSize(13)
        .fontWeight(FontWeight.Bold)
        .fontColor(rssiColor(a.rssi))
        .width(34)
        .textAlign(TextAlign.End)

      Column() {
        Text(a.ssid)
          .fontSize(13)
          .fontWeight(a.isCurrent ? FontWeight.Bold : FontWeight.Normal)
          .fontColor(a.isCurrent ? '#0006CF' : '#111827')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${a.bssid}  ·  CH${a.channel}`)
          .fontSize(9)
          .fontColor('#9CA3AF')
          .maxLines(1)
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Text(a.band)
        .fontSize(11)
        .fontColor('#6B7280')
      Text(`${a.widthMhz}M`)
        .fontSize(11)
        .fontColor(a.widthMhz >= 160 ? '#7C3AED' : (a.widthMhz >= 80 ? '#0006CF' : '#6B7280'))
        .width(40)
        .textAlign(TextAlign.End)
    }
    .width('100%')
    .height(34)
    .padding({ left: 4, right: 4 })
    .borderRadius(8)
    .backgroundColor(a.isCurrent ? '#ECEDFC' : Color.Transparent)
  }

  @Builder
  Fab() {
    Stack() {
      // 监测中：按钮外圈一圈缓慢扩散的光环
      if (this.running) {
        Circle()
          .width(60)
          .height(60)
          .fill('#0006CF')
          .opacity(this.haloOn ? 0 : 0.35)
          .scale({ x: this.haloOn ? 1.55 : 1, y: this.haloOn ? 1.55 : 1 })
          .animation({ duration: 1600, curve: Curve.EaseOut, iterations: -1, playMode: PlayMode.Normal })
          .onAppear(() => {
            this.haloOn = true;
          })
          .onDisAppear(() => {
            this.haloOn = false;
          })
      }
      Stack() {
        // 圆角三角 ↔ 圆角方块，系统符号的替换动效
        SymbolGlyph(this.running ? $r('sys.symbol.square_fill') : $r('sys.symbol.play_fill'))
          .fontSize(this.running ? 22 : 26)
          .fontColor([Color.White])
          .symbolEffect(new ReplaceSymbolEffect(EffectScope.WHOLE), this.fabFlips)
          .margin({ left: this.running ? 0 : 3 })
      }
      .width(60)
      .height(60)
      .borderRadius(30)
      .backgroundColor('#0006CF')
      .shadow({ radius: 16, color: '#550006CF', offsetY: 6 })
      .scale({ x: this.fabPressed ? 0.9 : 1, y: this.fabPressed ? 0.9 : 1 })
      .animation({ duration: 160, curve: Curve.Sharp })
      .onTouch((e: TouchEvent) => {
        if (e.type === TouchType.Down) {
          this.fabPressed = true;
        } else if (e.type === TouchType.Up || e.type === TouchType.Cancel) {
          this.fabPressed = false;
        }
      })
      .onClick(() => {
        this.fabFlips++;
        this.toggle();
      })
    }
    .width(60)
    .height(60)
    .margin({ left: 20, right: 20, bottom: 16 })
    .accessibilityText(this.running ? T('停止监测', 'Stop monitoring') : T('开始监测', 'Start monitoring'))
  }

  build() {
    Stack({ alignContent: this.fabLeft ? Alignment.BottomStart : Alignment.BottomEnd }) {
    Scroll() {
      Column({ space: 12 }) {
        this.IpCard()

        // 当前连接（顶部集成漫游监测开关）
        this.WifiCard()

        if (this.sticky.length > 0) {
          Text(this.sticky)
            .fontSize(13)
            .fontColor('#92400E')
            .backgroundColor('#FEF3C7')
            .borderRadius(12)
            .padding(12)
            .width('100%')
        }

        SectionCard({ title: T('信号曲线', 'Signal') }) {
          RssiChart({ data: this.chart })
        }

        // 附近 AP
        Column() {
          Row({ space: 8 }) {
            Text(T('附近 AP', 'Nearby APs')).fontSize(16).fontWeight(FontWeight.Medium)
            Text(`${this.apTotal}`).fontSize(12).fontColor('#9CA3AF')
            Blank()
            // 全部 / 当前 SSID 切换
            Row() {
              this.FilterPill(T('全部', 'All'), false)
              this.FilterPill(T('当前 SSID', 'This SSID'), true)
            }
            .padding(2)
            .borderRadius(14)
            .backgroundColor('#F3F4F6')
          }
          .width('100%')

          if (this.apTotal === 0) {
            Text(this.apOnlyCurrent ? T('未扫描到当前 SSID 的其他 AP', 'No other APs found for this SSID') : T('暂无扫描结果（系统会定期扫描）', 'No scan results yet (the system scans periodically)'))
              .fontSize(13)
              .fontColor('#6B7280')
              .margin({ top: 8 })
          }

          ForEach(this.apRows, (row: ApRow) => {
            if (row.header) {
              this.ApHeader(row.gen, row.count)
            } else if (row.ap !== null) {
              this.ApLine(row.ap)
            }
          }, (row: ApRow) => row.key)
        }
        .width('100%')
        .padding({ left: 12, right: 12, top: 16, bottom: 12 })
        .backgroundColor(Color.White)
        .borderRadius(16)
        .alignItems(HorizontalAlign.Start)
      }
      .padding({ left: 16, right: 16, top: 8, bottom: 96 })
    }
    .scrollBar(BarState.Off)
    .align(Alignment.Top)
    .height('100%')

    this.Fab()
    }
    .width('100%')
    .height('100%')
  }
}
