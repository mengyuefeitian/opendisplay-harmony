/**
 * Isolated device-name editor, for the same reason iOS has a separate
 * DeviceNameField subview (OpenSidecarPhoneApp.swift:377): the Status section
 * above re-renders on every stream update, and a TextField that is rebuilt
 * mid-tap loses focus ("tap twice to edit"). This component owns its own
 * draft and does not observe the receiver/session state, so a 500 ms stats
 * poll cannot steal focus while the user types.
 *
 * Visual: iOS Android-style input row inside the 设备 card — a 24vp-radius
 * field on a tinted surface with a compact accent 保存 button.
 */
import { SettingIcon } from './SettingIcon';
import { t } from '../common/I18n';

@Component
export struct DeviceNameField {
  @Prop @Watch('onNameProp') name: string = '';
  onSave: (raw: string) => void = () => {};
  @State private draft: string = '';

  aboutToAppear(): void {
    this.draft = this.name;
  }

  /** Parent normalised / restored the name: reflect it in the field. */
  onNameProp(): void {
    this.draft = this.name;
  }

  build() {
    Row() {
      Row() {
        SettingIcon({ name: 'device', tone: 'blue' })
          .margin({ right: 10 })
        TextInput({ text: this.draft, placeholder: t($r('app.string.device_name')) })
          .fontSize(14)
          .fontColor($r('app.color.od_text_1'))
          .placeholderColor($r('app.color.od_text_3'))
          .backgroundColor(Color.Transparent)
          .height(40)
          .layoutWeight(1)
          .onChange((value: string) => { this.draft = value; })
      }
      .height(44)
      .borderRadius(12)
      .backgroundColor($r('app.color.od_field'))
      .padding({ left: 12, right: 12 })
      .alignItems(VerticalAlign.Center)
      .layoutWeight(1)

      Button(t($r('app.string.save')))
        .fontSize(13)
        .height(40)
        .backgroundColor($r('app.color.od_accent'))
        .fontColor(Color.White)
        .borderRadius(12)
        .margin({ left: 8 })
        .onClick(() => { this.onSave(this.draft); })
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 10, bottom: 10 })
  }
}
