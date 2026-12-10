/**
 * One label/value line in the metrics panel, styled as a card row: 12fp label
 * in tertiary text, 12fp value in primary text, with an inset divider so the
 * dense diagnostic numbers stay scannable.
 *
 * This is a component rather than an @Builder on purpose: a @Builder invoked
 * with by-value arguments snapshots its arguments at build time and never
 * refreshes them. A component takes the same values as @Prop, which follows
 * the parent's 500ms poll.
 */
@Component
export struct InfoRow {
  @Prop label: string;
  @Prop value: string;
  @Prop labelWidth: number = 96;
  @Prop showDivider: boolean = true;
  // The 关于 group follows the mockup's 44vp .kv rows; diagnostic panels keep
  // the compact default. 0 means "use the compact height".
  @Prop rowHeight: number = 0;

  build() {
    Column() {
      Row() {
        Text(this.label)
          .fontSize(12)
          .fontColor($r('app.color.od_text_3'))
          .width(this.labelWidth)
        Text(this.value)
          .fontSize(12)
          .fontColor($r('app.color.od_text_1'))
          .layoutWeight(1)
      }
      .width('100%')
      .height(this.rowHeight > 0 ? this.rowHeight : 36)
      .padding({ left: 12, right: 12, top: 9, bottom: 9 })
      .alignItems(VerticalAlign.Center)

      if (this.showDivider) {
        Row()
          .width('100%')
          .height(1)
          .backgroundColor($r('app.color.od_divider'))
          .margin({ left: 12 })
      }
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }
}
