/**
 * Idle screen — the product face of the receiver, mirroring the iOS app's
 * idle view: branding, one status line, connection hints, and an entry into
 * diagnostics. Shown whenever no stream is live.
 *
 * This is a custom component rather than an @Builder on purpose: a builder
 * nested inside the page's Stack resolved `height('100%')` against its own
 * content height, so the column hugged the top edge no matter which
 * container declared the percentage. A component receives the parent's
 * constraint properly.
 *
 * Colours come from the same resource tokens as the settings pages so the
 * unconnected home screen and the settings sheet share one light/dark theme.
 * Layout, video stacking and the onTouch pass-through are untouched.
 */
import { t } from '../common/I18n';

@Component
export struct IdleView {
  @Prop paused: boolean;
  @Prop listening: boolean;
  @Prop serviceName: string;
  @Prop recentHosts: string[];
  @Prop isLandscape: boolean;
  onResume: () => void = () => {};
  /** Opens the official-style Settings sheet (Android "Settings & Help"). */
  onShowSettings: () => void = () => {};

  /**
   * The upstream brand mark, not a redrawn approximation: this is the same
   * `applogo.png` the iOS app shows at the top of its idle view
   * (`Image("AppLogo").frame(width: 132)` in OpenSidecarPhoneApp.swift).
   * It is transparent-background, so it sits on the dark page directly and
   * keeps the two screens with smiley faces that the launcher icon uses.
   */
  @Builder
  Logo(size: number) {
    Image($r('app.media.app_logo'))
      .width(size)
      .height(size)
      .objectFit(ImageFit.Contain)
      .draggable(false)
  }

  @Builder
  HintRow(text: string) {
    Row() {
      Column()
        .width(6).height(6).borderRadius(3)
        .backgroundColor($r('app.color.od_accent'))
        .margin({ top: 7, right: 10 })
      Text(text)
        .fontSize(14)
        .fontColor($r('app.color.od_text_2'))
        .lineHeight(21)
        .layoutWeight(1)
    }
    .alignItems(VerticalAlign.Top)
    .width('100%')
  }

  @Builder
  StatusPill() {
    Row() {
      Column()
        .width(7).height(7).borderRadius(4)
        .backgroundColor(this.paused
          ? $r('app.color.od_status_fg')
          : (this.listening
            ? $r('app.color.od_icon_teal')
            : $r('app.color.od_status_fg')))
        .margin({ right: 8 })
      Text(this.paused ? t($r('app.string.paused')) : (this.listening ? t($r('app.string.waiting_for_computer')) : t($r('app.string.starting'))))
        .fontSize(14)
        .fontColor($r('app.color.od_text_1'))
    }
    .padding({ left: 14, right: 16, top: 8, bottom: 8 })
    .backgroundColor($r('app.color.od_card'))
    .borderRadius(16)
    .border({ width: 1, color: $r('app.color.od_divider') })
  }

  @Builder
  HintCard() {
    Column() {
      this.HintRow(t($r('app.string.idle_hint_wired')))
      this.HintRow(t($r('app.string.idle_hint_keep_open')))
      this.HintRow(t($r('app.string.idle_hint_touch')))
    }
    .padding(18)
    .backgroundColor($r('app.color.od_card'))
    .borderRadius(16)
    .border({ width: 1, color: $r('app.color.od_divider') })
    .width('100%')
  }

  @Builder
  RecentLine() {
    if (this.recentHosts.length > 0) {
      Row() {
        Text(t($r('app.string.last_connection'))).fontSize(12).fontColor($r('app.color.od_text_2'))
        Text(this.recentHosts[0]).fontSize(12).fontColor($r('app.color.od_text_1')).margin({ left: 8 })
        if (this.recentHosts.length > 1) {
          Text(t($r('app.string.and_n_more'), this.recentHosts.length))
            .fontSize(12).fontColor($r('app.color.od_text_2')).margin({ left: 6 })
        }
      }
    }
  }

  @Builder
  Actions() {
    Column() {
      if (this.paused) {
        Button(t($r('app.string.resume_display')))
          .width('100%')
          .height(46)
          .backgroundColor($r('app.color.od_accent'))
          .fontColor(Color.White)
          .borderRadius(23)
          .onClick(() => this.onResume())
      }
      Button(t($r('app.string.settings_and_help')))
        .width('100%')
        .height(44)
        .backgroundColor(Color.Transparent)
        .fontColor($r('app.color.od_text_2'))
        .borderRadius(22)
        .border({ width: 1, color: $r('app.color.od_divider') })
        .onClick(() => this.onShowSettings())
        .margin({ top: this.paused ? 10 : 0 })
      Text(this.serviceName.length > 0 ? this.serviceName : t($r('app.string.registering_service')))
        .fontSize(11)
        .fontColor($r('app.color.od_text_3'))
        .margin({ top: 12 })
    }
    .width('100%')
  }

  @Builder
  PortraitBody() {
    Column() {
      this.Logo(132)

      Text('OpenDisplay')
        .fontSize(32)
        .fontWeight(FontWeight.Bold)
        .fontColor($r('app.color.od_text_1'))
        .margin({ top: 20 })

      Text(t($r('app.string.tagline')))
        .fontSize(15)
        .fontColor($r('app.color.od_text_2'))
        .margin({ top: 8 })

      Column() { this.StatusPill() }.margin({ top: 28 })
      Column() { this.HintCard() }.margin({ top: 30 }).width('100%')
      Column() { this.RecentLine() }.margin({ top: 16 })
      Column() { this.Actions() }.margin({ top: 30 }).width('100%')
    }
    .width('100%')
    .padding({ left: 28, right: 28 })
    .visibility(this.isLandscape ? Visibility.None : Visibility.Visible)
  }

  /**
   * Landscape: brand on the left, actions on the right. A phone on its side
   * is only ~430vp tall, which cannot stack the portrait column without
   * pushing the buttons off-screen.
   */
  @Builder
  LandscapeBody() {
    Row() {
      Column() {
        this.Logo(104)
        Text('OpenDisplay')
          .fontSize(28)
          .fontWeight(FontWeight.Bold)
          .fontColor($r('app.color.od_text_1'))
          .margin({ top: 14 })
        Text(t($r('app.string.tagline')))
          .fontSize(13)
          .fontColor($r('app.color.od_text_2'))
          .margin({ top: 4 })
        Column() { this.StatusPill() }.margin({ top: 16 })
      }
      .width('42%')
      .height('100%')
      .justifyContent(FlexAlign.Center)
      .alignItems(HorizontalAlign.Center)

      Scroll() {
        Column() {
          this.HintCard()
          Column() { this.RecentLine() }.margin({ top: 12 })
          Column() { this.Actions() }.margin({ top: 16 }).width('100%')
        }
        .width('100%')
      }
      .layoutWeight(1)
      .height('100%')
      .align(Alignment.Center)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 30, right: 30, top: 14, bottom: 14 })
    .visibility(this.isLandscape ? Visibility.Visible : Visibility.None)
  }

  build() {
    Column() {
      this.PortraitBody()
      this.LandscapeBody()
    }
    .width('100%')
    .height('100%')
    .justifyContent(FlexAlign.Center)
    .backgroundColor($r('app.color.od_page'))
    // Paint under the gesture indicator so the idle screen reads as one
    // continuous surface instead of a card above the system strip.
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }
}
