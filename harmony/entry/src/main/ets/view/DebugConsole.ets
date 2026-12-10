import { InfoRow } from './InfoRow';
import { t } from '../common/I18n';
import { ActionButton } from './ActionButton';

/**
 * Debug console — the POC probe surface, kept reachable from 设置与诊断 so a
 * later regression can still be bisected without a rebuild.
 *
 * It is deliberately a separate component: it reads ~20 values, and keeping
 * them as @Prop means this panel's elements are the only ones re-rendered
 * when a counter ticks. Everything here operates on the live objects the page
 * owns (mDNS, decoder, session) through callbacks — the console holds no
 * state of its own.
 *
 * Rows and buttons are components, not @Builder helpers: a @Builder called
 * with by-value arguments freezes its arguments at build time, which left the
 * settings page showing stale counters and a replay button stuck on its
 * initial label.
 */
const BG: string = '#0A0A0D';
const ACCENT: string = '#6C6CFF';
const TEXT: string = '#F2F2F7';
const TEXT_FAINT: string = '#55556A';

@Component
export struct DebugConsole {
  @Prop visible: boolean;
  @Prop hevcSupported: boolean;
  @Prop registered: boolean;
  @Prop serviceName: string;
  @Prop surfaceReady: boolean;
  @Prop streamAus: number;
  @Prop replaying: boolean;
  @Prop framesReceived: number;
  @Prop videoFrames: number;
  @Prop controlFrames: number;
  @Prop cursorMsgs: number;
  @Prop cursorRate: number;
  @Prop cursorGapMs: number;
  @Prop cursorSeq: number;
  @Prop cursorDropped: number;
  @Prop spriteCount: number;
  @Prop decodePushed: number;
  @Prop decodeRendered: number;
  @Prop decodeErrors: number;
  @Prop decodeAvgMs: number;
  @Prop note: string;

  onClose: () => void = () => {};
  onProbeHevc: () => void = () => {};
  onRegister: () => void = () => {};
  onUnregister: () => void = () => {};
  onLoadStream: () => void = () => {};
  onStartReplay: () => void = () => {};
  onStopReplay: () => void = () => {};
  onResendHello: () => void = () => {};
  onKeyframe: () => void = () => {};
  onSendClosing: () => void = () => {};
  onRestartSession: () => void = () => {};

  @Builder
  Section(title: string) {
    Text(title)
      .fontSize(13)
      .fontWeight(FontWeight.Medium)
      .fontColor(ACCENT)
      .width('100%')
      .margin({ top: 18, bottom: 6 })
  }

  @Builder
  Hint(text: string) {
    Text(text)
      .fontSize(11)
      .fontColor(TEXT_FAINT)
      .lineHeight(16)
      .width('100%')
      .margin({ top: 6 })
  }

  build() {
    Column() {
      Row() {
        Text(t($r('app.string.debug_console'))).fontSize(17).fontWeight(FontWeight.Medium).fontColor(TEXT)
        Blank()
        Text(t($r('app.string.close')))
          .fontSize(15)
          .fontColor(ACCENT)
          .padding({ left: 12, right: 4, top: 8, bottom: 8 })
          .onClick(() => this.onClose())
      }
      .width('100%')
      .padding({ bottom: 8 })

      Scroll() {
        Column() {
          this.Section(t($r('app.string.debug_sec_caps')))
          InfoRow({ label: t($r('app.string.hevc_decoder')), labelWidth: 110,
            value: this.hevcSupported ? t($r('app.string.present')) : t($r('app.string.not_probed_absent')) })
          InfoRow({ label: t($r('app.string.service_name')), labelWidth: 110,
            value: this.serviceName.length > 0 ? this.serviceName : '-' })
          InfoRow({ label: 'mDNS', labelWidth: 110,
            value: this.registered ? t($r('app.string.broadcasting')) : t($r('app.string.not_broadcasting')) })
          InfoRow({ label: 'surface', labelWidth: 110,
            value: this.surfaceReady ? t($r('app.string.ready')) : t($r('app.string.not_ready')) })
          Row({ space: 8 }) {
            ActionButton({ label: t($r('app.string.probe_hevc')), primary: false,
              action: () => this.onProbeHevc() })
            ActionButton({ label: t($r('app.string.reregister')), primary: false,
              action: () => this.onRegister() })
            ActionButton({ label: t($r('app.string.unregister')), primary: false,
              action: () => this.onUnregister() })
          }
          .width('100%')
          .margin({ top: 6 })

          this.Section(t($r('app.string.debug_sec_replay')))
          InfoRow({ label: t($r('app.string.test_stream')), labelWidth: 110, value: 'hevc_1052x2288.h265' })
          InfoRow({ label: t($r('app.string.aus_split')), labelWidth: 110, value: `${this.streamAus}` })
          InfoRow({ label: t($r('app.string.status')), labelWidth: 110,
            value: this.replaying ? t($r('app.string.replaying')) : t($r('app.string.idle_state')) })
          Row({ space: 8 }) {
            ActionButton({ label: t($r('app.string.load_stream')), primary: false,
              action: () => this.onLoadStream() })
            ActionButton({
              label: this.replaying ? t($r('app.string.stop_replay')) : t($r('app.string.start_replay')),
              primary: true,
              action: () => {
                if (this.replaying) {
                  this.onStopReplay();
                } else {
                  this.onStartReplay();
                }
              }
            })
          }
          .width('100%')
          .margin({ top: 6 })
          this.Hint(t($r('app.string.debug_replay_hint')))

          this.Section(t($r('app.string.debug_sec_actions')))
          Row({ space: 8 }) {
            ActionButton({ label: t($r('app.string.resend_hello')), primary: false,
              action: () => this.onResendHello() })
            ActionButton({ label: t($r('app.string.request_keyframe')), primary: false,
              action: () => this.onKeyframe() })
          }
          .width('100%')
          .margin({ top: 6 })
          Row({ space: 8 }) {
            ActionButton({ label: t($r('app.string.send_closing')), primary: false,
              action: () => this.onSendClosing() })
            ActionButton({ label: t($r('app.string.restart_session')), primary: false,
              action: () => this.onRestartSession() })
          }
          .width('100%')
          .margin({ top: 8 })

          this.Section(t($r('app.string.debug_sec_counters')))
          InfoRow({ label: t($r('app.string.frames_recv_video_ctrl')), labelWidth: 110,
            value: `${this.framesReceived} / ${this.videoFrames} / ${this.controlFrames}` })
          InfoRow({ label: t($r('app.string.cursor_msgs_rate')), labelWidth: 110,
            value: t($r('app.string.cursor_msgs_summary'), this.cursorMsgs, this.cursorRate) })
          InfoRow({ label: t($r('app.string.cursor_max_gap')), labelWidth: 110,
            value: `${this.cursorGapMs} ms` })
          InfoRow({ label: t($r('app.string.cursor_seq_drop')), labelWidth: 110,
            value: `${this.cursorSeq} / ${this.cursorDropped}` })
          InfoRow({ label: 'sprite', labelWidth: 110, value: t($r('app.string.received_n'), this.spriteCount) })
          InfoRow({ label: t($r('app.string.decode_push_render')), labelWidth: 110,
            value: `${this.decodePushed} / ${this.decodeRendered}` })
          InfoRow({ label: t($r('app.string.decode_err_avg')), labelWidth: 110,
            value: `${this.decodeErrors} / ${this.decodeAvgMs} ms` })
          this.Hint(t($r('app.string.debug_reading_hint')))

          this.Section(t($r('app.string.debug_latest')))
          Text(this.note.length > 0 ? this.note : '-')
            .fontSize(11)
            .fontColor(TEXT_FAINT)
            .width('100%')
            .margin({ top: 4, bottom: 40 })
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .padding({ left: 20, right: 20, top: 24, bottom: 12 })
    .backgroundColor(BG)
    .visibility(this.visible ? Visibility.Visible : Visibility.None)
  }
}
