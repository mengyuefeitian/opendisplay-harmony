/**
 * Page's visual anchor: a 16vp card with the product logo, name, version
 * badge, a live connection state dot + badge, and three read-only metrics
 * (listening / connection / stream). Replaces the flat "小标题 + 裸标签值行"
 * status block in the old settings page (design mockup: .hero).
 */
@Component
export struct StatusHero {
  @Prop connected: boolean = false;
  @Prop listening: boolean = false;
  @Prop streamText: string = '—';

  build() {
    Column() {
      Row() {
        // Real product logo (base/media/app_logo.png, transparent blue mark).
        // The mockup's generic line-art monitor was a stand-in; the product
        // mark is more recognisable at this 44vp anchor.
        Image($r('app.media.app_logo'))
          .width(44)
          .height(44)
          .objectFit(ImageFit.Contain)
          .backgroundColor($r('app.color.od_field'))
          .borderRadius(10)
          .margin({ right: 12 })

        Column() {
          Text('OpenDisplay')
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.od_text_1'))
          Text('扩展显示器接收端')
            .fontSize(12)
            .fontColor($r('app.color.od_text_3'))
            .margin({ top: 2 })
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        Text('1.0.0')
          .fontSize(11)
          .fontColor($r('app.color.od_text_3'))
          .padding({ left: 8, right: 8, top: 3, bottom: 3 })
          .backgroundColor($r('app.color.od_field'))
          .borderRadius(10)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 12 })

      Row()
        .width('100%')
        .height(1)
        .backgroundColor($r('app.color.od_divider'))

      Row() {
        Circle()
          .width(8)
          .height(8)
          .fill(this.connected ? $r('app.color.od_icon_teal') : $r('app.color.od_status_fg'))
          .margin({ right: 8 })
        Text(this.connected ? '已连接' : '等待电脑连接')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.od_text_1'))
        Text(this.connected ? '已连接' : '待连接')
          .fontSize(11)
          .fontColor($r('app.color.od_status_fg'))
          .backgroundColor($r('app.color.od_status_bg'))
          .borderRadius(9)
          .padding({ left: 8, right: 8, top: 2, bottom: 2 })
          .margin({ left: 8 })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 12 })

      Row() {
        this.Metric('监听', this.listening ? '端口 9000' : '未监听')
        this.Metric('连接', this.connected ? '已连接' : '未连接')
        this.Metric('画面', this.streamText)
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 16 })
    }
    .width('100%')
    .backgroundColor($r('app.color.od_card'))
    .borderRadius(16)
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  Metric(label: string, value: string) {
    Column() {
      Text(label)
        .fontSize(11)
        .fontColor($r('app.color.od_text_3'))
      Text(value)
        .fontSize(12)
        .fontColor($r('app.color.od_text_1'))
        .margin({ top: 3 })
    }
    .layoutWeight(1)
    .alignItems(HorizontalAlign.Start)
  }
}
