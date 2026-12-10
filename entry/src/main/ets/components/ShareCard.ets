import { window } from '@kit.ArkUI';
import { common } from '@kit.AbilityKit';
import { geoLocationManager } from '@kit.LocationKit';
import { image } from '@kit.ImageKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { systemShare } from '@kit.ShareKit';
import { uniformTypeDescriptor } from '@kit.ArkData';
import { PublicIpInfo } from '../model/Types';
import { LocationTracker } from '../services/LocationTracker';
import { flagEmoji, requestLocation } from '../utils/Platform';

const BRAND = '#0006CF';
const CARD_ID = 'wifiroam_share_card';
const NOTCH = 22;   // 票根缺角直径

function two(v: number): string {
  return v < 10 ? `0${v}` : `${v}`;
}

/**
 * 网络打卡卡片：横屏展示“我在哪 + 我的出口 IP”，可保存到图库或调用系统分享。
 * 打开时把窗口切到横屏，关闭时恢复。
 */
@Component
export struct ShareCard {
  @Prop pub: PublicIpInfo | null = null;
  @Prop v6: string = '';
  onClose: () => void = () => {};

  @State place: string = '';          // 主标题：城市
  @State district: string = '';       // 区县
  @State spot: string = '';           // 道路门牌 / 地标（打码时隐藏）
  @State coords: string = '';
  @State coordsShort: string = '';
  @State locating: boolean = true;
  @State fromIp: boolean = false;     // 没拿到 GPS，用 IP 归属地代替
  @State masked: boolean = false;     // 隐藏 IP 后两段、坐标精度
  @State busy: boolean = false;
  private stamp: number = Date.now();

  aboutToAppear(): void {
    this.setOrientation(window.Orientation.LANDSCAPE);
    this.locate();
  }

  aboutToDisappear(): void {
    this.setOrientation(window.Orientation.UNSPECIFIED);
  }

  private ctx(): common.UIAbilityContext {
    return this.getUIContext().getHostContext() as common.UIAbilityContext;
  }

  private async setOrientation(o: window.Orientation): Promise<void> {
    try {
      const w = await window.getLastWindow(this.ctx());
      await w.setPreferredOrientation(o);
    } catch (e) {
      // 不支持旋转时按竖屏显示
    }
  }

  // ───────────── 位置 ─────────────

  private async locate(): Promise<void> {
    let lat = 0;
    let lon = 0;
    let ok = false;
    try {
      if (await requestLocation(this.ctx())) {
        const l = await geoLocationManager.getCurrentLocation({
          priority: geoLocationManager.LocationRequestPriority.FIRST_FIX, timeoutMs: 6000
        });
        lat = l.latitude;
        lon = l.longitude;
        ok = true;
      }
    } catch (e) {
      const l = LocationTracker.lastKnown();
      if (l !== null) {
        lat = l.latitude;
        lon = l.longitude;
        ok = true;
      }
    }
    if (ok) {
      this.coords = `${Math.abs(lat).toFixed(4)}°${lat >= 0 ? 'N' : 'S'}  ${Math.abs(lon).toFixed(4)}°${lon >= 0 ? 'E' : 'W'}`;
      this.coordsShort = `${Math.abs(lat).toFixed(1)}°${lat >= 0 ? 'N' : 'S'}  ${Math.abs(lon).toFixed(1)}°${lon >= 0 ? 'E' : 'W'}`;
      try {
        const list = await geoLocationManager.getAddressesFromLocation({
          locale: 'zh', latitude: lat, longitude: lon, maxItems: 1
        });
        if (list.length > 0) {
          const a = list[0];
          this.place = a.locality ?? a.subAdministrativeArea ?? a.administrativeArea ?? a.countryName ?? '';
          this.district = a.subLocality ?? '';
          if (this.district.length === 0 && (a.countryName ?? '') !== this.place) {
            this.district = a.countryName ?? '';
          }
          this.spot = `${a.roadName ?? ''}${a.premises ?? ''}`;
        }
      } catch (e) {
        // 逆地理编码失败：只显示坐标
      }
    }
    if (this.place.length === 0) {
      // 退回到 IP 归属地
      const p = this.pub;
      this.fromIp = true;
      this.place = p !== null ? (p.city.length > 0 ? p.city : (p.region.length > 0 ? p.region : p.country)) : '未知位置';
      this.district = p !== null && p.city.length > 0 ? [p.region, p.country].filter((s: string) => s.length > 0 &&
        s !== p.city).join(' · ') : '';
    }
    this.locating = false;
  }

  // ───────────── 展示文本 ─────────────

  private ipText(): string {
    const ip = this.pub?.ip ?? '—';
    if (!this.masked) {
      return ip;
    }
    if (ip.includes('.')) {
      const s = ip.split('.');
      return s.length === 4 ? `${s[0]}.${s[1]}.•••.•••` : ip;
    }
    const s = ip.split(':');
    return s.length > 2 ? `${s[0]}:${s[1]}:••••` : ip;
  }

  private v6Text(): string {
    if (this.v6.length === 0) {
      return '不支持';
    }
    if (!this.masked) {
      return this.v6;
    }
    const s = this.v6.split(':');
    return s.length > 2 ? `${s[0]}:${s[1]}:••••:••••` : this.v6;
  }

  private areaText(): string {
    const parts: string[] = [];
    if (this.district.length > 0) {
      parts.push(this.district);
    }
    if (!this.masked && this.spot.length > 0) {
      parts.push(this.spot);
    }
    return parts.join(' · ');
  }

  private tzText(): string {
    const tz = this.pub?.timezone ?? '';
    const i = tz.lastIndexOf('/');
    return tz.length === 0 ? '—' : (i >= 0 ? tz.substring(i + 1) : tz).replace(/_/g, ' ');
  }

  private timeText(): string {
    const d = new Date(this.stamp);
    return `${d.getFullYear()}.${two(d.getMonth() + 1)}.${two(d.getDate())}  ${two(d.getHours())}:${two(d.getMinutes())}`;
  }

  private serial(): string {
    // 根据时间生成一个看起来像票号的编号，纯装饰
    return `NO.${(this.stamp % 100000000).toString(36).toUpperCase().padStart(6, '0')}`;
  }

  private regionText(): string {
    const p = this.pub;
    if (p === null) {
      return '';
    }
    const parts = [p.country];
    if (p.region.length > 0 && p.region !== p.country) {
      parts.push(p.region);
    }
    return parts.filter((s: string) => s.length > 0).join(' · ');
  }

  // ───────────── 导出 ─────────────

  private async snapshotPng(): Promise<ArrayBuffer> {
    const pm = await this.getUIContext().getComponentSnapshot().get(CARD_ID, { scale: 1.5 });
    const packer = image.createImagePacker();
    try {
      return await packer.packToData(pm, { format: 'image/png', quality: 100 });
    } finally {
      packer.release();
      pm.release();
    }
  }

  private async saveToGallery(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const data = await this.snapshotPng();
      const helper = photoAccessHelper.getPhotoAccessHelper(this.ctx());
      const uri = await helper.createAsset(photoAccessHelper.PhotoType.IMAGE, 'png');
      const f = fileIo.openSync(uri, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE);
      try {
        fileIo.writeSync(f.fd, data);
      } finally {
        fileIo.closeSync(f);
      }
      this.toast('已保存到图库');
    } catch (e) {
      this.toast(`保存失败：${(e as Error).message}`);
    } finally {
      this.busy = false;
    }
  }

  private async share(): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const data = await this.snapshotPng();
      const path = `${this.ctx().cacheDir}/wifiroam-checkin.png`;
      const f = fileIo.openSync(path, fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.CREATE | fileIo.OpenMode.TRUNC);
      try {
        fileIo.writeSync(f.fd, data);
      } finally {
        fileIo.closeSync(f);
      }
      const shared = new systemShare.SharedData({
        utd: uniformTypeDescriptor.UniformDataType.PNG,
        uri: fileUri.getUriFromPath(path),
        title: `我在${this.place}的网络打卡`
      });
      const ctl = new systemShare.ShareController(shared);
      await ctl.show(this.ctx(), {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DETAIL
      });
    } catch (e) {
      this.toast(`分享失败：${(e as Error).message}`);
    } finally {
      this.busy = false;
    }
  }

  private toast(message: string): void {
    try {
      this.getUIContext().getPromptAction().showToast({ message: message });
    } catch (e) {
      // 忽略
    }
  }

  // ───────────── UI ─────────────

  @Builder
  Field(label: string, value: string, mono: boolean) {
    Column({ space: 2 }) {
      Text(label)
        .fontSize(9)
        .fontColor('#8A8FA8')
        .letterSpacing(1.2)
      Text(value)
        .fontSize(13)
        .maxFontSize(13)
        .minFontSize(9)
        .heightAdaptivePolicy(TextHeightAdaptivePolicy.MIN_FONT_SIZE_FIRST)
        .fontWeight(FontWeight.Medium)
        .fontColor('#11142B')
        .fontFamily(mono ? 'monospace' : 'HarmonyOS Sans')
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
    .layoutWeight(1)
  }

  /** 卡片左侧蓝色区域的装饰：同心圆（像信号/等高线）+ 细网格 */
  @Builder
  Pattern() {
    Stack() {
      ForEach([1, 2, 3, 4, 5], (i: number) => {
        Circle()
          .width(70 * i)
          .height(70 * i)
          .fillOpacity(0)
          .stroke('#FFFFFF')
          .strokeOpacity(0.10 - i * 0.012)
          .strokeWidth(1)
      }, (i: number) => `${i}`)
    }
    .width(360)
    .height(360)
    .position({ right: -150, bottom: -170 })
  }

  @Builder
  Card() {
    Row() {
      // 左：位置
      Stack({ alignContent: Alignment.TopStart }) {
        this.Pattern()

        Column() {
          Row({ space: 6 }) {
            Text() {
              Span('WiFi').fontColor(Color.White)
              Span('Roam').fontColor('#9EA3FF')
            }
            .fontSize(15)
            .fontWeight(FontWeight.Bolder)
            Text('NETWORK CHECK-IN')
              .fontSize(8)
              .fontColor('#CCFFFFFF')
              .letterSpacing(1.5)
              .padding({ left: 6, right: 6, top: 2, bottom: 2 })
              .borderRadius(4)
              .border({ width: 0.5, color: '#66FFFFFF' })
          }

          Blank()

          Text(this.fromIp ? '📶 IP 定位' : '📍 我在')
            .fontSize(11)
            .fontColor('#CCFFFFFF')
          Text(this.locating ? '定位中…' : this.place)
            .fontSize(34)
            .fontWeight(FontWeight.Bold)
            .fontColor(Color.White)
            .maxLines(1)
            .minFontSize(20)
            .maxFontSize(34)
            .heightAdaptivePolicy(TextHeightAdaptivePolicy.MIN_FONT_SIZE_FIRST)
            .margin({ top: 2 })
          if (this.areaText().length > 0) {
            Text(this.areaText())
              .fontSize(13)
              .fontColor('#E6FFFFFF')
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 2 })
          }

          Blank()

          Column({ space: 2 }) {
            Text(this.timeText())
              .fontSize(11)
              .fontFamily('monospace')
              .fontColor('#E6FFFFFF')
            if (this.coords.length > 0) {
              Text(this.masked ? this.coordsShort : this.coords)
                .fontSize(10)
                .fontFamily('monospace')
                .fontColor('#99FFFFFF')
            }
          }
          .alignItems(HorizontalAlign.Start)
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .height('100%')
        .padding({ left: 22, right: 18, top: 18, bottom: 16 })
      }
      .width('54%')
      .height('100%')
      .backgroundColor(BRAND)
      .clip(true)

      // 票根撕线：上下两个半圆缺角用 DST_OUT 从卡片上“挖掉”，屏幕上透出背景，保存的 PNG 里是透明的
      Column() {
        Circle()
          .width(NOTCH)
          .height(NOTCH)
          .fill(Color.Black)
          .margin({ top: -NOTCH / 2 })
          .blendMode(BlendMode.DST_OUT)
        Blank()
        Line()
          .startPoint([0, 0])
          .endPoint([0, 200])
          .height('76%')
          .stroke('#D5D8E6')
          .strokeWidth(1)
          .strokeDashArray([4, 4])
        Blank()
        Circle()
          .width(NOTCH)
          .height(NOTCH)
          .fill(Color.Black)
          .margin({ bottom: -NOTCH / 2 })
          .blendMode(BlendMode.DST_OUT)
      }
      .width(NOTCH)
      .height('100%')
      .margin({ left: -NOTCH / 2, right: -NOTCH / 2 })
      .zIndex(2)

      // 右：网络
      Column() {
        Row({ space: 8 }) {
          Text(this.pub ? flagEmoji(this.pub.countryCode) : '🌐').fontSize(20)
          Text(this.regionText())
            .fontSize(12)
            .fontColor('#11142B')
            .fontWeight(FontWeight.Medium)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Text(this.serial())
            .fontSize(8)
            .fontFamily('monospace')
            .fontColor('#A0A4B8')
        }
        .width('100%')

        Column({ space: 2 }) {
          Text('PUBLIC IP')
            .fontSize(9)
            .fontColor('#8A8FA8')
            .letterSpacing(1.2)
          Text(this.ipText())
            .fontSize(24)
            .maxFontSize(24)
            .minFontSize(14)
            .heightAdaptivePolicy(TextHeightAdaptivePolicy.MIN_FONT_SIZE_FIRST)
            .maxLines(1)
            .fontWeight(FontWeight.Bold)
            .fontFamily('monospace')
            .fontColor(BRAND)
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%')
        .margin({ top: 12 })

        Row({ space: 10 }) {
          this.Field('运营商 ISP', (this.pub?.isp ?? '').length > 0 ? this.pub?.isp ?? '' : '—', false)
        }
        .width('100%')
        .margin({ top: 10 })

        Row({ space: 10 }) {
          this.Field('AS 号', (this.pub?.asn ?? '').length > 0 ? this.pub?.asn ?? '' : '—', true)
          this.Field('时区', this.tzText(), false)
        }
        .width('100%')
        .margin({ top: 8 })

        Row() {
          this.Field('IPv6', this.v6Text(), true)
        }
        .width('100%')
        .margin({ top: 8 })

        Blank()

        Row({ space: 6 }) {
          // 装饰用条码
          Row({ space: 1.5 }) {
            ForEach([3, 1, 2, 1, 1, 3, 1, 2, 2, 1, 3, 1, 1, 2, 1, 3, 2, 1, 1, 2], (w: number, i: number) => {
              Row().width(w).height(14).backgroundColor('#11142B').opacity(i % 5 === 0 ? 0.5 : 0.85)
            }, (w: number, i: number) => `${i}`)
          }
          Blank()
          Text('wifiroam · 漫游检测')
            .fontSize(8)
            .fontColor('#A0A4B8')
        }
        .width('100%')
      }
      .layoutWeight(1)
      .height('100%')
      .padding({ left: 22, right: 18, top: 16, bottom: 14 })
      .backgroundColor(Color.White)
    }
    .id(CARD_ID)
    .onClick(() => {})   // 点卡片本身不关闭
    .height('100%')
    .aspectRatio(1.75)
    .borderRadius(20)
    .clip(true)
    .backgroundColor(Color.White)
    // 离屏合成：子组件的 DST_OUT 只擦除卡片自身，截图时缺角为透明像素
    .blendMode(BlendMode.SRC_OVER, BlendApplyType.OFFSCREEN)
  }

  @Builder
  ToolBtn(sym: Resource, label: string, primary: boolean, action: () => void) {
    Column({ space: 4 }) {
      SymbolGlyph(sym)
        .fontSize(20)
        .fontColor([primary ? Color.White : '#11142B'])
      Text(label)
        .fontSize(10)
        .fontColor(primary ? Color.White : '#4B5068')
    }
    .width(64)
    .height(58)
    .justifyContent(FlexAlign.Center)
    .borderRadius(16)
    .backgroundColor(primary ? BRAND : '#F2F3F8')
    .onClick(action)
  }

  build() {
    Row({ space: 24 }) {
      Stack() {
        this.Card()
      }
      .height('78%')
      // 不加阴影：阴影按整块圆角矩形绘制，会在缺角处留下一圈与卡片轮廓不符的边

      Column({ space: 12 }) {
        this.ToolBtn($r('sys.symbol.xmark'), '关闭', false, () => this.onClose())
        this.ToolBtn($r('sys.symbol.eye_slash'), this.masked ? '显示' : '打码', false, () => {
          this.masked = !this.masked;
        })
        // 保存到图库用安全控件：无需申请相册权限
        Column({ space: 0 }) {
          SaveButton({ icon: SaveIconStyle.FULL_FILLED, buttonType: ButtonType.Normal })
            .width(64)
            .height(34)
            .iconSize(20)
            .iconColor('#11142B')
            .backgroundColor('#F2F3F8')   // 安全控件不支持透明背景，用与按钮底色等效的不透明色
            .borderRadius(0)
            .padding({ top: 10, bottom: 0 })
            .onClick((e: ClickEvent, result: SaveButtonOnClickResult) => {
              if (result === SaveButtonOnClickResult.SUCCESS) {
                this.saveToGallery();
              } else {
                this.toast('未获得保存权限');
              }
            })
          Text('保存').fontSize(10).fontColor('#4B5068').margin({ top: 2 })
        }
        .width(64)
        .height(58)
        .borderRadius(16)
        .clip(true)
        .backgroundColor('#F2F3F8')
        this.ToolBtn($r('sys.symbol.share'), '分享', true, () => this.share())
      }
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    // 半透明 + 背景模糊：能隐约看到后面的首页
    .backgroundColor('#590A0C1A')
    .backgroundBlurStyle(BlurStyle.Thin, { colorMode: ThemeColorMode.DARK })
    .expandSafeArea([SafeAreaType.SYSTEM])
    .onClick(() => this.onClose())
  }
}
