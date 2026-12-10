/**
 * A tappable settings row, the counterpart of iOS NavigationLink / Android
 * Preference. It is a Button (not a Row with onClick): inside a Scroll the
 * gesture judge rejects plain onClick on bare containers, so a Text/Row link
 * silently does nothing on device. Button keeps its own click recognizer.
 */
const SURFACE: string = '#15151C';
const TEXT: string = '#F2F2F7';
const TEXT_DIM: string = '#8A8A99';
const ACCENT: string = '#6C6CFF';

@Component
export struct SettingsRow {
  @Prop title: string = '';
  @Prop subtitle: string = '';
  onTap: () => void = () => {};

  build() {
    Button({ type: ButtonType.Normal, stateEffect: true }) {
      Row() {
        Column() {
          Text(this.title)
            .fontSize(14)
            .fontColor(TEXT)
            .width('100%')
          if (this.subtitle.length > 0) {
            Text(this.subtitle)
              .fontSize(11)
              .fontColor(TEXT_DIM)
              .width('100%')
              .margin({ top: 3 })
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)
        Text('›')
          .fontSize(17)
          .fontColor(ACCENT)
          .margin({ left: 8 })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
    .backgroundColor(SURFACE)
    .borderRadius(10)
    .onClick(() => { this.onTap(); })
  }
}
