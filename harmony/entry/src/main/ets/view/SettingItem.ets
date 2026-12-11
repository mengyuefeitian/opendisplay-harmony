/**
 * One settings list row: 28vp rounded icon container with a vector line icon
 * traced from the design mockup, 16fp title + 12fp subtitle, and either a
 * chevron (navigation) or a standard switch. Row height >= 46vp per
 * HarmonyOS touch-target spec. The divider is inset to the text start (54vp)
 * instead of running edge to edge.
 *
 * Navigation rows are Buttons so their click recognizer survives the parent
 * Scroll's gesture judge (a bare Row.onClick was silently rejected on device).
 */
import { SettingIcon } from './SettingIcon';

@Component
export struct SettingItem {
  @Prop icon: string = '';
  @Prop tone: string = 'blue';       // blue | teal | orange | violet | gray
  @Prop title: string = '';
  @Prop subtitle: string = '';
  @Prop trailing: string = 'chevron'; // chevron | toggle | none
  @Prop toggleOn: boolean = false;
  @Prop showDivider: boolean = true;
  // 关于 group uses the mockup's 48vp .row rows; other groups keep 52vp.
  @Prop rowHeight: number = 52;
  // 二级菜单：上游项目的附属链接缩进一级、字号更小、颜色更淡，避免喧宾夺主。
  @Prop indent: number = 0;
  @Prop subtle: boolean = false;
  onTap: () => void = () => {};
  onToggle: (on: boolean) => void = () => {};

  @Builder
  IconBadge() {
    Row() {
      SettingIcon({ name: this.icon, tone: this.tone })
    }
    .width(28)
    .height(28)
    .borderRadius(8)
    .backgroundColor(this.IconBg())
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .margin({ right: 12 })
  }

  IconBg(): Resource {
    if (this.tone === 'teal') {
      return $r('app.color.od_icon_teal_bg');
    } else if (this.tone === 'orange') {
      return $r('app.color.od_icon_orange_bg');
    } else if (this.tone === 'violet') {
      return $r('app.color.od_icon_violet_bg');
    } else if (this.tone === 'gray') {
      return $r('app.color.od_icon_gray_bg');
    }
    return $r('app.color.od_icon_blue_bg');
  }

  @Builder
  RowContent() {
    Row() {
      if (this.icon.length > 0) {
        this.IconBadge()
      }
      Column() {
        Text(this.title)
          .fontSize(this.subtle ? 14 : 16)
          .fontColor(this.subtle ? $r('app.color.od_text_2') : $r('app.color.od_text_1'))
          .width('100%')
        if (this.subtitle.length > 0) {
          Text(this.subtitle)
            .fontSize(this.subtle ? 11 : 12)
            .fontColor($r('app.color.od_text_3'))
            .width('100%')
            .margin({ top: 2 })
        }
      }
      .layoutWeight(1)
      .alignItems(HorizontalAlign.Start)

      if (this.trailing === 'chevron') {
        Text('›')
          .fontSize(22)
          .fontColor($r('app.color.od_text_3'))
          .margin({ left: 8 })
      } else if (this.trailing === 'toggle') {
        Toggle({ type: ToggleType.Switch, isOn: this.toggleOn })
          .selectedColor($r('app.color.od_accent'))
          .onChange((on: boolean) => { this.onToggle(on); })
          .margin({ left: 8 })
      }
    }
    .width('100%')
    .height(this.rowHeight)
    .alignItems(VerticalAlign.Center)
    .padding({ left: 12 + this.indent, right: 12, top: 6, bottom: 6 })
  }

  build() {
    Column() {
      if (this.trailing === 'toggle') {
        this.RowContent()
      } else {
        Button({ type: ButtonType.Normal, stateEffect: true }) {
          this.RowContent()
        }
        .width('100%')
        .backgroundColor(Color.Transparent)
        .padding(0)
        .onClick(() => { this.onTap(); })
      }
      if (this.showDivider) {
        Row()
          .width('100%')
          .height(1)
          .backgroundColor($r('app.color.od_divider'))
          .margin({ left: (this.icon.length > 0 ? 52 : 12) + this.indent })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
