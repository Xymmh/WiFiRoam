import { T } from '../utils/I18n';
@Builder
function emptyBuilder() {
}

/** 标签 + 值 的一行，值可长按复制 */
@Component
export struct InfoRow {
  @Prop label: string = '';
  @Prop value: string = '';
  @Prop valueColor: string = '#111827';

  build() {
    Row() {
      Text(this.label)
        .fontSize(14)
        .fontColor('#6B7280')
        .width(96)
      Text(this.value.length > 0 ? this.value : '—')
        .fontSize(14)
        .fontColor(this.valueColor)
        .layoutWeight(1)
        .textAlign(TextAlign.End)
        .copyOption(CopyOptions.LocalDevice)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ top: 3, bottom: 3 })
  }
}

/** 小标签 */
@Component
export struct Tag {
  @Prop text: string = '';
  @Prop color: string = '#0006CF';
  @Prop on: boolean = true;

  build() {
    Text(this.text)
      .fontSize(11)
      .fontColor(this.on ? Color.White : '#9CA3AF')
      .backgroundColor(this.on ? this.color : '#E5E7EB')
      .borderRadius(8)
      .padding({ left: 6, right: 6, top: 2, bottom: 2 })
  }
}

/** 白色圆角卡片 */
@Component
export struct SectionCard {
  @Prop title: string = '';
  @Prop badge: string = '';
  @Prop badgeColor: string = '#8A8F99';
  @BuilderParam content: () => void = emptyBuilder;

  build() {
    Column({ space: 6 }) {
      if (this.title.length > 0) {
        Row() {
          Text(this.title)
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .layoutWeight(1)
          if (this.badge.length > 0) {
            Tag({ text: this.badge, color: this.badgeColor })
          }
        }
        .width('100%')
        .margin({ bottom: 4 })
      }
      this.content()
    }
    .width('100%')
    .padding(16)
    .backgroundColor(Color.White)
    .borderRadius(16)
    .alignItems(HorizontalAlign.Start)
  }
}

/**
 * Wi-Fi 代际徽章：代际越高视觉越“贵”
 *  - Wi-Fi 7：紫色实心 + ✦ + 紫色外发光
 *  - Wi-Fi 6 / 6E：品牌蓝实心
 *  - Wi-Fi 5：浅青底 + 青色字
 *  - Wi-Fi 4 及更老：灰色描边
 * big=true 用于当前连接卡片（略大），false 用于附近 AP 分组标题
 */
@Component
export struct GenBadge {
  @Prop gen: number = 0;
  @Prop sixE: boolean = false;   // 6 GHz 频段的 Wi-Fi 6 显示为 6E
  @Prop big: boolean = false;

  private label(): string {
    if (this.gen < 4) {
      return T('旧', 'Old');
    }
    return this.gen === 6 && this.sixE ? '6E' : this.gen.toString();
  }

  private fg(): string {
    if (this.gen >= 6) {
      return '#FFFFFF';
    }
    return this.gen === 5 ? '#0E7490' : '#6B7280';
  }

  private bg(): ResourceColor {
    if (this.gen >= 7) {
      return '#7C3AED';
    }
    if (this.gen === 6) {
      return '#0006CF';
    }
    return this.gen === 5 ? '#E0F5F7' : Color.Transparent;
  }

  build() {
    // 所有代际统一尺寸：固定高度 20、最小宽度 48，内容居中；✦ 只做角标，不占布局
    Row({ space: 2 }) {
      Text('Wi-Fi')
        .fontSize(9)
        .fontWeight(FontWeight.Medium)
        .fontColor(this.fg())
        .opacity(this.gen >= 6 ? 0.85 : 1)
      Text(this.label())
        .fontSize(13)
        .fontWeight(FontWeight.Bolder)
        .fontStyle(this.gen >= 6 ? FontStyle.Italic : FontStyle.Normal)
        .fontColor(this.fg())
        .lineHeight(15)
    }
    .height(20)
    .constraintSize({ minWidth: 48 })
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Bottom)
    .padding({ left: 7, right: 7, bottom: 2 })
    .borderRadius(7)
    .backgroundColor(this.bg())
    .border(this.gen < 5 ? { width: 1, color: '#D1D5DB' } : { width: 0 })
    .shadow(this.gen >= 7 ? { radius: 8, color: '#667C3AED', offsetY: 2 } :
      (this.gen === 6 ? { radius: 4, color: '#330006CF', offsetY: 1 } :
        { radius: 0, color: Color.Transparent }))
    .overlay(this.gen >= 7 ? this.Spark() : undefined, { align: Alignment.TopEnd, offset: { x: -2, y: 1 } })
  }

  @Builder
  Spark() {
    Text('✦').fontSize(7).fontColor('#FDE68A')
  }
}
