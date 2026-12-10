import { InfoRow } from './InfoRow';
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
        Text('调试控制台').fontSize(17).fontWeight(FontWeight.Medium).fontColor(TEXT)
        Blank()
        Text('关闭')
          .fontSize(15)
          .fontColor(ACCENT)
          .padding({ left: 12, right: 4, top: 8, bottom: 8 })
          .onClick(() => this.onClose())
      }
      .width('100%')
      .padding({ bottom: 8 })

      Scroll() {
        Column() {
          this.Section('① 能力与广播')
          InfoRow({ label: 'HEVC 解码器', labelWidth: 110,
            value: this.hevcSupported ? '存在' : '未探测 / 不存在' })
          InfoRow({ label: '服务名', labelWidth: 110,
            value: this.serviceName.length > 0 ? this.serviceName : '-' })
          InfoRow({ label: 'mDNS', labelWidth: 110,
            value: this.registered ? '广播中' : '未广播' })
          InfoRow({ label: 'surface', labelWidth: 110,
            value: this.surfaceReady ? '就绪' : '未就绪' })
          Row({ space: 8 }) {
            ActionButton({ label: '探测 HEVC', primary: false,
              action: () => this.onProbeHevc() })
            ActionButton({ label: '重新注册', primary: false,
              action: () => this.onRegister() })
            ActionButton({ label: '注销', primary: false,
              action: () => this.onUnregister() })
          }
          .width('100%')
          .margin({ top: 6 })

          this.Section('② 本地回放（不经过网络）')
          InfoRow({ label: '测试码流', labelWidth: 110, value: 'hevc_1052x2288.h265' })
          InfoRow({ label: '已拆 AU', labelWidth: 110, value: `${this.streamAus}` })
          InfoRow({ label: '状态', labelWidth: 110,
            value: this.replaying ? '回放中' : '空闲' })
          Row({ space: 8 }) {
            ActionButton({ label: '加载码流', primary: false,
              action: () => this.onLoadStream() })
            ActionButton({
              label: this.replaying ? '停止回放' : '开始回放',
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
          this.Hint('回放会先断开会话并接管 surface：用来单独验证解码/上屏，' +
            '把「画面不动」和「网络不通」分开。停止后自动回到等待连接。')

          this.Section('③ 会话动作')
          Row({ space: 8 }) {
            ActionButton({ label: '重发 hello', primary: false,
              action: () => this.onResendHello() })
            ActionButton({ label: '请求关键帧', primary: false,
              action: () => this.onKeyframe() })
          }
          .width('100%')
          .margin({ top: 6 })
          Row({ space: 8 }) {
            ActionButton({ label: '发 closing', primary: false,
              action: () => this.onSendClosing() })
            ActionButton({ label: '重启会话', primary: false,
              action: () => this.onRestartSession() })
          }
          .width('100%')
          .margin({ top: 8 })

          this.Section('④ 原始计数')
          InfoRow({ label: '帧 收/视频/控制', labelWidth: 110,
            value: `${this.framesReceived} / ${this.videoFrames} / ${this.controlFrames}` })
          InfoRow({ label: '光标 消息/速率', labelWidth: 110,
            value: `${this.cursorMsgs} 条 · ${this.cursorRate}/s` })
          InfoRow({ label: '光标 最大间隔', labelWidth: 110,
            value: `${this.cursorGapMs} ms` })
          InfoRow({ label: '光标 序号/丢弃', labelWidth: 110,
            value: `${this.cursorSeq} / ${this.cursorDropped}` })
          InfoRow({ label: 'sprite', labelWidth: 110, value: `收到 ${this.spriteCount} 个` })
          InfoRow({ label: '解码 推入/渲染', labelWidth: 110,
            value: `${this.decodePushed} / ${this.decodeRendered}` })
          InfoRow({ label: '解码 错误/平均', labelWidth: 110,
            value: `${this.decodeErrors} / ${this.decodeAvgMs} ms` })
          this.Hint('判读：速率 ≥80/s 仍然一顿一顿 → 瓶颈在本机渲染；' +
            '速率 <30/s 或「最大间隔」远超 35ms → 瓶颈在 WiFi/UDP。' +
            '「丢弃」持续增长说明序号倒序，属于乱序而非丢帧。')

          this.Section('最近一条')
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
