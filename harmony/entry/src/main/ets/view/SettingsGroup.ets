/**
 * A settings section: 12.5fp group title, a 16vp-radius card holding the
 * rows, and an optional 11fp footer. Mirrors the redesigned settings mockup
 * (design/settings-redesign-nav.html), HarmonyOS card spec: page margin 12vp,
 * card radius 16vp, 12vp gutter, title 20vp above / 8vp below the card.
 *
 * @BuilderParam carries the caller's rows so the card is a single surface
 * (no nested cards), which is the flat look the design calls for.
 */
@Component
export struct SettingsGroup {
  @Prop title: string = '';
  @Prop footer: string = '';
  @BuilderParam content: () => void = this.placeholder;

  @Builder
  placeholder() {
  }

  build() {
    Column() {
      if (this.title.length > 0) {
        Text(this.title)
          .fontSize(12.5)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.od_text_2'))
          .width('100%')
          .margin({ top: 20, bottom: 8 })
          .padding({ left: 4 })
      }

      Column() {
        this.content()
      }
      .width('100%')
      .backgroundColor($r('app.color.od_card'))
      .borderRadius(16)

      if (this.footer.length > 0) {
        Text(this.footer)
          .fontSize(11)
          .fontColor($r('app.color.od_text_3'))
          .lineHeight(16)
          .width('100%')
          .margin({ top: 6 })
          .padding({ left: 4, right: 4 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
