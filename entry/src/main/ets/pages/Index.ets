import { HomeTab } from '../views/HomeTab';
import { RecordsTab } from '../views/RecordsTab';
import { surveys } from '../services/SurveyStore';
import { BrandHeader } from '../components/Logo';
import { ShareCard } from '../components/ShareCard';
import { PublicIpInfo, RoamEvent, RoamKind } from '../model/Types';
import { monitor, RoamMonitor } from '../services/RoamMonitor';
import { vibrator } from '@kit.SensorServiceKit';
import { T } from '../utils/I18n';

const PAGE_BG = '#F2F3F5';

@Entry
@Component
struct Index {
  @State current: number = 0;
  @Provide('shareOpen') shareOpen: boolean = false;
  @Provide('sharePub') sharePub: PublicIpInfo | null = null;
  @Provide('shareV6') shareV6: string = '';
  @Provide('shareSsid') shareSsid: string = '';
  private titles: string[] = [T('检测', 'Live'), T('记录', 'Records')];

  // 漫游提醒横幅
  @State bannerOn: boolean = false;
  @State bannerTitle: string = '';
  @State bannerSub: string = '';
  @State bannerGain: string = '';
  @State bannerDelta: string = '';
  private bannerTimer: number = -1;
  private onRoam: (e: RoamEvent) => void = (e: RoamEvent) => this.notifyRoam(e);

  aboutToAppear(): void {
    surveys.init(this.getUIContext().getHostContext() as Context);
    monitor.addRoamListener(this.onRoam);
  }

  aboutToDisappear(): void {
    monitor.removeRoamListener(this.onRoam);
    clearTimeout(this.bannerTimer);
  }

  private static tail(b: string): string {
    return b.length > 5 ? b.substring(b.length - 5) : b;
  }

  private notifyRoam(e: RoamEvent): void {
    // 震动：优先用系统预置的“通知”触感，不支持时退回 60ms 短震
    try {
      vibrator.startVibration({ type: 'preset', effectId: 'haptic.notice.success', count: 1 },
        { id: 0, usage: 'notification' }).catch(() => {
        vibrator.startVibration({ type: 'time', duration: 60 }, { id: 0, usage: 'notification' }).catch(() => {});
      });
    } catch (err) {
      // 无震动能力
    }
    const ch = e.toChannel > 0 ? ` CH${e.toChannel}` : '';
    this.bannerTitle = e.kind === RoamKind.L2 ? T('已漫游到新 AP', 'Roamed to a new AP') : RoamMonitor.kindText(e.kind);
    this.bannerSub = `${Index.tail(e.fromBssid)} → ${Index.tail(e.toBssid)} · ${e.toBand}${ch}`;
    const d = e.toRssi - e.fromRssi;
    this.bannerGain = `${e.toRssi} dBm`;
    this.bannerDelta = d !== 0 ? T(`较前 ${d > 0 ? '+' : ''}${d}`, `${d > 0 ? '+' : ''}${d} dB`) : `${e.fromRssi} dBm`;
    clearTimeout(this.bannerTimer);
    this.getUIContext().animateTo({ duration: 280, curve: Curve.Friction }, () => {
      this.bannerOn = true;
    });
    this.bannerTimer = setTimeout(() => {
      this.getUIContext().animateTo({ duration: 220 }, () => {
        this.bannerOn = false;
      });
    }, 3500);
  }

  @Builder
  RoamBanner() {
    Row({ space: 12 }) {
      Stack() {
        SymbolGlyph($r('sys.symbol.arrow_left_arrow_right'))
          .fontSize(18)
          .fontColor([Color.White])
      }
      .width(36)
      .height(36)
      .borderRadius(18)
      .backgroundColor('#0006CF')

      Column({ space: 2 }) {
        Text(this.bannerTitle)
          .fontSize(14)
          .fontWeight(FontWeight.Bold)
          .fontColor('#11142B')
        Text(this.bannerSub)
          .fontSize(11)
          .fontColor('#6B7080')
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)

      Column({ space: 1 }) {
        Text(this.bannerGain)
          .fontSize(14)
          .fontColor('#0006CF')
          .fontWeight(FontWeight.Bold)
        Text(this.bannerDelta)
          .fontSize(10)
          .fontColor('#8A8FA8')
      }
      .alignItems(HorizontalAlign.End)
    }
    .width('92%')
    .padding({ left: 12, right: 14, top: 10, bottom: 10 })
    .borderRadius(20)
    .backgroundColor('#F7FFFFFF')
    .backgroundBlurStyle(BlurStyle.Thick)
    .shadow({ radius: 24, color: '#26000000', offsetY: 6 })
    .margin({ top: 8 })
    .onClick(() => {
      clearTimeout(this.bannerTimer);
      this.getUIContext().animateTo({ duration: 200 }, () => {
        this.bannerOn = false;
      });
    })
  }

  @Builder
  TabBar(index: number) {
    Column({ space: 3 }) {
      Text(this.titles[index])
        .fontSize(14)
        .fontWeight(this.current === index ? FontWeight.Bold : FontWeight.Normal)
        .fontColor(this.current === index ? '#0006CF' : '#6B7280')
      Divider()
        .width(this.current === index ? 16 : 0)
        .strokeWidth(3)
        .color('#0006CF')
        .lineCap(LineCapStyle.Round)
        .animation({ duration: 200 })
    }
    .width('100%')
    .height('100%')
    .padding({ top: 9 })
    .justifyContent(FlexAlign.Start)   // 文字靠上，下方留给系统手势条
  }

  build() {
    Stack() {
    Column() {
      BrandHeader()

      Tabs({ barPosition: BarPosition.End, index: this.current }) {
        TabContent() {
          HomeTab()
        }.tabBar(this.TabBar(0))

        TabContent() {
          RecordsTab()
        }.tabBar(this.TabBar(1))
      }
      .layoutWeight(1)
      .barHeight(52)
      .barBackgroundColor(PAGE_BG)
      .divider({ strokeWidth: 0.5, color: '#E3E5E8' })
      .onChange((i: number) => {
        this.current = i;
      })
    }
    .width('100%')
    .height(LayoutPolicy.matchParent)
    .backgroundColor(PAGE_BG)
    // 布局延伸到底部手势条区域：导航栏贴近屏幕底部，手势条叠在导航栏下半部的留白上
    .ignoreLayoutSafeArea([LayoutSafeAreaType.SYSTEM], [LayoutSafeAreaEdge.BOTTOM])
    // 背景延伸到状态栏和底部手势条下方，整屏同色（只扩展绘制区域，不影响布局）
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])

    // IP 打卡卡片：半透明浮层盖在整个页面上
    if (this.shareOpen) {
      ShareCard({
        pub: this.sharePub,
        v6: this.shareV6,
        ssid: this.shareSsid,
        onClose: () => {
          this.getUIContext().animateTo({ duration: 200 }, () => {
            this.shareOpen = false;
          });
        }
      })
        .transition(TransitionEffect.OPACITY)
    }

    // 漫游提醒：从顶部滑入
    if (this.bannerOn) {
      Column() {
        this.RoamBanner()
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Center)
      .hitTestBehavior(HitTestMode.Transparent)
      .transition(TransitionEffect.translate({ y: -120 }).combine(TransitionEffect.OPACITY))
    }
    }
    .width('100%')
    .height('100%')
  }
}
