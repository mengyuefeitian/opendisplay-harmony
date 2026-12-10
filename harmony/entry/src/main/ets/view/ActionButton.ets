/**
 * Buttons in the debug console.
 *
 * A component (not an @Builder helper) because the replay button's label
 * flips between 开始回放 and 停止回放: by-value @Builder arguments are frozen
 * at build time, so the label would never change.
 */
@Component
export struct ActionButton {
  @Prop label: string;
  @Prop primary: boolean;
  action: () => void = () => {};

  build() {
    Button(this.label)
      .layoutWeight(1)
      .height(36)
      .fontSize(13)
      .fontColor(this.primary ? '#FFFFFF' : '#F2F2F7')
      .backgroundColor(this.primary ? '#6C6CFF' : '#22222E')
      .borderRadius(8)
      .onClick(() => this.action())
  }
}
