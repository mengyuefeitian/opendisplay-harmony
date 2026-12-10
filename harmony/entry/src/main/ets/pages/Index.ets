import { common, Want } from '@kit.AbilityKit';
import { window } from '@kit.ArkUI';
import { display } from '@kit.ArkUI';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { image } from '@kit.ImageKit';
import { preferences } from '@kit.ArkData';
import pasteboard from '@ohos.pasteboard';
import promptAction from '@ohos.promptAction';
import util from '@ohos.util';
import { MdnsProbe, MdnsProbeState } from '../probe/MdnsProbe';
import { DecoderBridge, DecoderStats } from '../probe/DecoderBridge';
import { ReceiverSession, ReceiverState, CursorSprite } from '../probe/ReceiverSession';
import { DeviceIdentity } from '../probe/DeviceIdentity';
import { IdleView } from '../view/IdleView';
import { CursorTrack } from '../view/CursorView';
import { VideoLayer } from '../view/VideoLayer';
import { DebugConsole } from '../view/DebugConsole';
import { InfoRow } from '../view/InfoRow';
import { DeviceNameField } from '../view/DeviceNameField';
import { SettingsGroup } from '../view/SettingsGroup';
import { SettingItem } from '../view/SettingItem';
import { StatusHero } from '../view/StatusHero';
import {
  TouchGestures, GesturePoint, GestureOutput, GestureScheduler
} from '../protocol/TouchGestures';
import { AppPrefs, AppSettings } from '../probe/AppPrefs';
import { EventLog } from '../probe/EventLog';

const STREAM_FILE: string = 'hevc_1052x2288.h265';
const STREAM_WIDTH: number = 1052;
const STREAM_HEIGHT: number = 2288;

// Palette: a calm near-black so the panel reads as an extension display, not
// as an app. Accent is the same indigo used by the mac sender.
const BG: string = '#0A0A0D';
const SURFACE: string = '#15151C';
const ACCENT: string = '#6C6CFF';
const TEXT: string = '#F2F2F7';
const TEXT_DIM: string = '#8A8A99';

/**
 * Navigation destination names. Path B: the system owns a real NavPathStack
 * instead of the old single-page visibility stack. Stack depth is visible to
 * the OS, so the edge-swipe-back gesture (both screen edges on HarmonyOS) pops
 * one destination at a time and only exits the ability when the stack is empty.
 * Kept as constants so push/pop and the navDestination builder cannot drift.
 */
const DEST_SETTINGS: string = 'settings';
const DEST_LOG: string = 'log';
const DEST_METRICS: string = 'metrics';
const DEST_DEBUG: string = 'debug';

/**
 * ArkTS rejects untyped object literals (arkts-no-untyped-obj-literals), so
 * the two callbacks consumed by TouchGestures are concrete classes rather than
 * `{ touch: ..., scroll: ... }` inline objects. Kept out of the struct so the
 * pure state machine stays free of ArkUI dependencies.
 */
class SessionGestureOutput implements GestureOutput {
  private readonly onTouch: (phase: string, x: number, y: number) => void;
  private readonly onScroll: (dx: number, dy: number) => void;

  constructor(onTouch: (phase: string, x: number, y: number) => void,
    onScroll: (dx: number, dy: number) => void) {
    this.onTouch = onTouch;
    this.onScroll = onScroll;
  }

  touch(phase: string, x: number, y: number): void {
    this.onTouch(phase, x, y);
  }

  scroll(dx: number, dy: number): void {
    this.onScroll(dx, dy);
  }
}

class TimerGestureScheduler implements GestureScheduler {
  schedule(delayMs: number, action: () => void): number {
    return setTimeout(action, delayMs);
  }

  cancel(handle: number): void {
    clearTimeout(handle);
  }
}

/**
 * Receiver UI. Two states, like the iOS receiver:
 *   idle       → branding, status, connection hints, diagnostics entry
 *   streaming  → immersive full-screen video, cursor overlay, exit affordance
 *
 * The XComponent is mounted once at a constant size (video aspect ratio) so
 * the decoder's surface is never torn down across state changes; the idle
 * screen is simply an opaque layer on top of it.
 */
@Entry
@Component
struct Index {
  @State private surfaceId: string = '';
  @State private hevcSupported: boolean = false;
  @State private probeNote: string = '尚未探测';
  @State private mdnsState: MdnsProbeState = {
    registered: false, serviceType: '-', serviceName: '-', message: '尚未注册'
  };
  @State private streamFrames: number = 0;
  @State private sessionState: ReceiverState = {
    listening: false, connected: false, peer: '-', helloSent: false,
    helloCount: 0, welcome: '-', streamCodec: '-', streamWidth: 0,
    streamHeight: 0, streamFps: 0, framesReceived: 0, videoFrames: 0,
    controlFrames: 0, cursorPort: 0, cursorUdp: '-', cursorAcked: false,
    cursorSeq: -1, cursorX: 0, cursorY: 0, cursorV: 0, cursorDropped: 0,
    cursorMsgs: 0, cursorRate: 0, cursorGapMs: 0,
    spriteCount: 0, spriteNote: '-',
    touchesSent: 0, scrollsSent: 0, clockOffsetMs: 0,
    capAgeMs: 0, capAgeAvgMs: 0, netMs: 0, encodeMs: 0,
    telemetryFrames: 0, lastCapMs: 0, lastMessage: 'idle'
  };

  // ---- UI state ----
  @State private streaming: boolean = false;   // connected && format known
  @State private paused: boolean = false;      // user deliberately stopped
  /**
   * Path B: real navigation stack owned by the system. All screens share this
   * page's @State through the navDestination builder, so no @Provide/@Store
   * indirection is needed — the destinations are built by this struct.
   */
  private readonly pathStack: NavPathStack = new NavPathStack();
  @State private logText: string = '';
  @State private logNote: string = '';
  private readonly logScroller: Scroller = new Scroller();
  private readonly titleScroller: Scroller = new Scroller();
  /**
   * NavDestination has no titleMode(Free), so the design's collapsing large
   * title is emulated in UI only: onScroll reads the absolute offset and flips
   * this flag past a hysteresis band (24 in / 8 out). Only the flip rebuilds,
   * so a 120Hz scroll does not re-render the page every frame. One page shows
   * at a time; open* resets it so a returned-to page starts expanded.
   */
  @State private titleCollapsed: boolean = false;
  @State private hudDim: boolean = false;      // info pill fades, exit stays
  // Immersive window: the layout is full-screen in BOTH states so the gesture
  // strip is transparent and shows the page background (no white bar). With a
  // visible status bar we must add its height back as top padding by hand.
  // Streaming hides the status bar and resets this to 0.
  @State private topInsetVp: number = 0;
  @State private rootW: number = 360;
  @State private rootH: number = 780;
  @State private viewW: number = 1;            // XComponent box, vp
  @State private viewH: number = 1;
  @State private touchNote: string = '';
  @State private recentHosts: string[] = [];
  /** P4: real receiver settings (the original POC had none, README 16.4). */
  @State private settings: AppSettings = AppPrefs.defaults();
  @State private showAnalytics: boolean = false;   // @State so Toggle re-renders
  @State private deviceNameDraft: string = '';
  // Debug console state (only meaningful on the debug destination).
  @State private replaying: boolean = false;
  @State private streamAus: number = 0;
  @State private debugNote: string = '';

  // Cursor overlay state. Mutated in place from the 120Hz cursor callback:
  // it lives in an @Observed object so a pointer sample re-renders only the
  // overlay's Image, not this page (see view/CursorView.ets).
  @State private cursorTrack: CursorTrack = new CursorTrack();
  @State private cursorNote: string = '未收到 sprite';
  @State private stats: DecoderStats = {
    width: 0, height: 0, framesPushed: 0, framesRendered: 0, decodeErrors: 0,
    avgMs: 0, minMs: 0, p95Ms: 0, maxMs: 0,
    avgCallbackMs: 0, maxCallbackMs: 0, avgFeedLagMs: 0, avgRenderMs: 0,
    state: 'idle', codecName: '-'
  };

  private readonly decoder: DecoderBridge = new DecoderBridge();
  private readonly mdns: MdnsProbe = new MdnsProbe();
  private readonly session: ReceiverSession = new ReceiverSession();
  private statsTimer: number = -1;
  private hudTimer: number = -1;
  private autoStarted: boolean = false;
  private decodeStarted: boolean = false;
  /**
   * Last known finger position in vp. On this ArkUI build an Up can arrive
   * with an empty event.touches, and changedTouches x/y can be 0 — which
   * normalises to the Mac menu bar. A lift with no usable touch falls back
   * here instead of emitting (0,0).
   */
  private lastTouchX: number = 0;
  private lastTouchY: number = 0;
  /** ArkUI finger id owning the current press (primary point for centroid). */
  private primaryTouchId: number = -1;

  /**
   * P2: the send-side state machine is a direct port of upstream
   * Android/.../protocol/TouchGestures.kt (tests/ holds its equivalence suite).
   * P1: EVERY abnormal exit calls gestures.cancel(), which emits `cancelled`
   * when a `began` was posted. Mac/InputInjector.swift keeps `isDown` with no
   * timeout — one lost release wedges the app under the pointer until it is
   * force-quit. That is the "drag a window into our display -> app freezes"
   * bug. There is deliberately no 50ms move/down hack here: the reference
   * implementation never had one.
   */
  private readonly gestures: TouchGestures = new TouchGestures(
    new SessionGestureOutput(
      (phase: string, x: number, y: number): void => {
        this.sendTouchLogged(phase, x, y);
      },
      (dx: number, dy: number): void => {
        this.session.sendScroll(dx, dy);
      }
    ),
    new TimerGestureScheduler(),
    8   // DRAG_SLOP_VP (vp). Upstream uses 10 px; 8 vp ≈ the same finger slop.
  );
  private cursorLogAt: number = 0;
  private decoderW: number = 0;
  private decoderH: number = 0;
  private frameTicks: number = 0;
  private lastFramesSeen: number = 0;
  private lastRenderedSeen: number = 0;
  private lastPeerHost: string = '';
  private lastConnectedForLog: boolean = false;
  // Sprite geometry from cursorImg (PROTOCOL.md 6.2), normalized to the video
  // raster. Kept off @State: only the derived pixel size reaches the overlay.
  private spriteNw: number = 0;
  private spriteNh: number = 0;
  private spriteAx: number = 0;
  private spriteAy: number = 0;

  aboutToAppear(): void {
    EventLog.append('app', 'OpenDisplay 启动');
    this.allowRotation();
    this.loadRecentHosts();
    // P4: restore the same keys the official iOS/Android receivers use.
    const context = getContext(this) as common.UIAbilityContext;
    this.settings = AppPrefs.load(context);
    this.showAnalytics = this.settings.showAnalytics;
    this.deviceNameDraft = this.settings.deviceName;
    // One probe at startup so 调试控制台 always reports a real answer
    // instead of "never asked".
    this.hevcSupported = this.decoder.probeHevcSupport();
    // Set the idle chrome once on cold start; it is also restored whenever
    // streaming ends.
    this.setImmersive(false);
  }

  aboutToDisappear(): void {
    if (this.statsTimer >= 0) {
      clearInterval(this.statsTimer);
      this.statsTimer = -1;
    }
    if (this.hudTimer >= 0) {
      clearTimeout(this.hudTimer);
      this.hudTimer = -1;
    }
    // P1: retract BEFORE the connection dies. `closing` tells the Mac to end
    // the session for good instead of redialing (PROTOCOL.md 6.1).
    this.gestures.cancel();
    EventLog.append('closing', '页面销毁，通知发送端结束会话');
    this.session.sendClosing();
    // Let the `closing` frame flush before the socket closes. stop() is async
    // and aboutToDisappear() cannot await it; without this delay the Mac sees
    // a dropped cable and redials within seconds (same 120ms as pauseAndExit).
    setTimeout(() => { this.session.stop(); }, 120);
    this.decoder.stop();
    this.decoder.reset();
    this.mdns.unregister();
  }

  /**
   * P1/P3: the page is hidden (home gesture, lock screen, another app).
   * PROTOCOL.md 6.1 distinguishes this from quitting: `sleeping` ends the
   * session with "reconnect on wake expected", while `closing` is final.
   * The press MUST be retracted first — this was the exact path that used to
   * leave Mac InputInjector.isDown stuck and the target app frozen.
   */
  onPageHide(): void {
    this.gestures.cancel();
    EventLog.append('sleeping', '页面隐藏，会话挂起等待唤醒');
    this.session.sendSleeping();
    this.cursorTrack.visible = false;
  }

  /** Wake: clear any stale press. Re-hello is driven by the sender's redial. */
  onPageShow(): void {
    this.gestures.cancel();
    EventLog.append('wake', '回到前台');
  }

  // ---------- path B navigation ----------
  // There is deliberately NO onBackPress() here. In path A the app had one
  // @Entry page and had to intercept the back gesture / synthesise a panel
  // stack, or HarmonyOS found no page to pop and destroyed the ability.
  // With Navigation + NavPathStack the OS owns the stack: an edge swipe back
  // (both screen edges) pops one NavDestination, and reaching the root is the
  // only path that exits. Two consumers would double-pop, so this page does
  // not handle back at all.

  private pushDestination(name: string): void {
    this.titleCollapsed = false;
    this.pathStack.pushPathByName(name, null, true);
  }

  /** Hysteresis so the collapsed state flips once, not on every scroll frame. */
  private onTitleScroll(): void {
    let y: number = 0;
    try {
      y = this.titleScroller.currentOffset().yOffset;
    } catch (error) {
      return;  // scroller not attached yet
    }
    if (!this.titleCollapsed && y > 24) {
      this.titleCollapsed = true;
    } else if (this.titleCollapsed && y < 8) {
      this.titleCollapsed = false;
    }
  }

  private closeTopPanel(): void {
    this.pathStack.pop(true);
  }

  private openSettings(): void {
    EventLog.append('nav', '打开设置');
    this.pushDestination(DEST_SETTINGS);
  }

  private openLog(): void {
    this.logText = EventLog.read();
    this.logNote = '';
    EventLog.append('nav', '打开连接日志');
    this.pushDestination(DEST_LOG);
    // The official log opens at the newest line. NavDestination mounts on
    // push, so wait one layout pass for the Scroller to attach.
    setTimeout(() => {
      try {
        this.logScroller.scrollEdge(Edge.Bottom);
      } catch (error) {
        // scroller not attached yet: harmless, the user can scroll manually
      }
    }, 60);
  }

  private openMetrics(): void {
    EventLog.append('nav', '打开详细指标');
    this.pushDestination(DEST_METRICS);
  }

  private openDebug(): void {
    EventLog.append('nav', '打开调试控制台');
    this.pushDestination(DEST_DEBUG);
  }

  /**
   * 连接与帮助里的三行是说明项（design 稿里没有 chevron），但用户点了却
   * 没有任何反馈。用系统弹窗把上游官方说明展开，避免做成假入口。
   */
  private showHelp(title: string, message: string): void {
    promptAction.showDialog({
      title: title,
      message: message,
      buttons: [{ text: '知道了', color: '#0A59F7' }]
    }).catch(() => {
      // Dialog is best-effort; a second tap still works if this one is lost.
    });
  }

  /**
   * NavDestination builder. Destinations are built from this struct's own
   * builders, so every @Builder call still sees the same @State (settings,
   * log text, live counters) as path A — no @Provide / AppStorage needed.
   * STANDARD (default) is correct here: the unconnected home page has no
   * video surface to keep rendering behind a transparent DIALOG sheet.
   */
  @Builder
  DestinationBuilder(name: string) {
    NavDestination() {
      if (name === DEST_SETTINGS) {
        this.SettingsPanel()
      } else if (name === DEST_LOG) {
        this.LogPanel()
      } else if (name === DEST_METRICS) {
        this.MetricsPanel()
      } else if (name === DEST_DEBUG) {
        this.DebugDestination()
      } else {
        // Fail loud instead of a silent blank page: if a route name ever
        // drifts, show it so it can be read on-device.
        Column() {
          Text('页面未找到').fontSize(18).fontColor($r('app.color.od_text_1'))
          Text(`route: ${name}`).fontSize(12).fontColor($r('app.color.od_text_3'))
            .margin({ top: 8 })
        }
        .width('100%')
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
      }
    }
    .hideTitleBar(true)
    .backgroundColor($r('app.color.od_page'))
    // Full-screen layout starts under the visible status bar; pad the
    // destination content down by its height (0 while streaming). The bottom
    // is deliberately NOT padded: the gesture strip is transparent and the
    // page background painted here shows through, so no white bar appears.
    .padding({ top: this.topInsetVp })
    // Default behavior is to pop one destination (return false). Log it so a
    // real-device session can prove the system back event reached this page.
    .onBackPressed(() => {
      EventLog.append('nav', `返回事件: ${name}`);
      return false;
    })
  }

  /** Connection log -> clipboard. Official iOS/Android use a share sheet. */
  private async copyLog(): Promise<void> {
    try {
      const data: pasteboard.PasteData = pasteboard.createData(
        pasteboard.MIMETYPE_TEXT_PLAIN, this.logText.length > 0 ? this.logText : ' ');
      await pasteboard.getSystemPasteboard().setData(data);
      this.logNote = '已复制';
    } catch (error) {
      this.logNote = '复制失败';
    }
  }

  private clearLog(): void {
    EventLog.clear();
    this.logText = '';
    this.logNote = '已清空';
  }

  // ---------- window ----------

  /** A second display is worth rotating: allow all four orientations. */
  private async allowRotation(): Promise<void> {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const win = await window.getLastWindow(context);
      await win.setPreferredOrientation(window.Orientation.AUTO_ROTATION);
    } catch (error) {
      // orientation is best effort on non-phone form factors
    }
  }

  /**
   * Immersive edge-to-edge in both states. The decisive detail (Huawei
   * architecture docs): navigationBarColor only tints the legacy 3-key bar —
   * the gesture strip is ALWAYS transparent and simply shows whatever the app
   * painted underneath. A white strip therefore means the layout never reached
   * that area. The fix is setWindowLayoutFullScreen(true) even when idle, and
   * add the status-bar height back as manual top padding so the top still
   * reads normally. Streaming hides the status bar and needs no such padding.
   */
  private async setImmersive(on: boolean): Promise<void> {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const win = await window.getLastWindow(context);
      const bars: Array<'status' | 'navigation'> = on ? [] : ['status'];
      // Full-screen layout in BOTH states. This is the switch that removes the
      // bottom white gesture strip: the strip turns transparent and shows the
      // page background painted underneath it.
      await win.setWindowLayoutFullScreen(true);
      await win.setWindowSystemBarEnable(bars);
      await win.setWindowKeepScreenOn(true);
      if (on) {
        this.topInsetVp = 0;
      } else {
        // Layout now starts at the physical top, under the (still visible)
        // status bar. Read its height in vp so build() can pad the content
        // down by exactly that much — top stays visually unchanged.
        const avoid = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
        this.topInsetVp = px2vp(avoid.topRect.height);
        const props: window.SystemBarProperties = {
          statusBarColor: '#FF0A0A0D',
          statusBarContentColor: '#FFFFFF',
          navigationBarColor: '#FF0A0A0D',
          navigationBarContentColor: '#FFFFFF'
        };
        await win.setWindowSystemBarProperties(props);
      }
    } catch (error) {
      // keep-screen-on / system bar control is best effort
    }
  }

  // ---------- session ----------

  /**
   * How old the picture on the glass is, in local ms. The last stamped
   * frame's capture time is on the sender clock; clockOffsetMs maps it to
   * ours (local = sender + offset). 0 before the first stamped frame.
   * This is the number to watch when the pointer feels ahead of the UI.
   */
  private frameAgeMs(): number {
    const cap: number = this.sessionState.lastCapMs;
    if (cap <= 0) return 0;
    return Math.max(0, Date.now() - (cap + this.sessionState.clockOffsetMs));
  }

  private videoRatio(): number {
    const w: number = this.sessionState.streamWidth;
    const h: number = this.sessionState.streamHeight;
    if (w > 0 && h > 0) {
      return w / h;
    }
    // Before streamConfig: the panel's own aspect in its current orientation.
    const panel = display.getDefaultDisplaySync();
    if (panel.width > 0 && panel.height > 0) {
      return panel.width / panel.height;
    }
    return 1024 / 2288;
  }

  /**
   * Create the hardware decoder for the raster the sender actually
   * announced. Called on the first frame of a session, and again after a
   * streamConfig that changed the size (rotation, sender-side canvas swap).
   */
  private ensureDecoder(): boolean {
    if (this.surfaceId.length === 0) {
      this.probeNote = 'XComponent surface 尚未就绪';
      return false;
    }
    const panel = display.getDefaultDisplaySync();
    const w: number = this.sessionState.streamWidth > 0
      ? this.sessionState.streamWidth : panel.width;
    const h: number = this.sessionState.streamHeight > 0
      ? this.sessionState.streamHeight : panel.height;
    const rc: number = this.decoder.init(this.surfaceId, w, h);
    if (rc !== 0) {
      this.probeNote = `解码器初始化失败 rc=${rc}`;
      return false;
    }
    this.decoderW = w;
    this.decoderH = h;
    return true;
  }

  /**
   * A streamConfig with a new raster must rebuild the codec: the hardware
   * decoder was configured for the old size, and a live HEVC stream has no
   * way to ask it to resize mid-GOP.
   */
  private rebuildDecoderIfNeeded(): void {
    if (!this.decodeStarted || this.replaying) return;
    const w: number = this.sessionState.streamWidth;
    const h: number = this.sessionState.streamHeight;
    if (w <= 0 || h <= 0) return;
    if (w === this.decoderW && h === this.decoderH) return;
    this.decoder.stop();
    this.decoder.reset();
    this.decodeStarted = false;
    this.probeNote = `流尺寸 ${this.decoderW}×${this.decoderH} → ${w}×${h}，重建解码器`;
    EventLog.append('decoder', `流尺寸变化 ${this.decoderW}×${this.decoderH} → ${w}×${h}，重建解码器`);
  }

  private refreshStats(): void {
    this.stats = this.decoder.getStats();
    this.sessionState = this.session.snapshot();
    if (this.sessionState.connected !== this.lastConnectedForLog) {
      this.lastConnectedForLog = this.sessionState.connected;
      EventLog.append('connect', this.sessionState.connected
        ? `已连接 ${this.sessionState.peer}` : '连接断开');
    }
    this.rebuildDecoderIfNeeded();
    const live: boolean = this.sessionState.connected && this.sessionState.streamWidth > 0;
    if (live !== this.streaming) {
      if (live) {
        this.enterStreaming();
      } else {
        this.leaveStreaming();
      }
    }
    if (this.sessionState.connected && this.sessionState.peer !== this.lastPeerHost) {
      this.lastPeerHost = this.sessionState.peer;
      this.rememberHost(this.sessionState.peer);
    }
  }

  private enterStreaming(): void {
    EventLog.append('stream', `开始显示 ${this.sessionState.streamWidth}×` +
      `${this.sessionState.streamHeight} @${this.sessionState.streamFps}fps ` +
      `对端 ${this.sessionState.peer}`);
    this.streaming = true;
    this.paused = false;
    this.hudDim = false;
    this.setImmersive(true);
    if (this.hudTimer >= 0) clearTimeout(this.hudTimer);
    // The info pill fades after a few seconds; the exit control stays.
    this.hudTimer = setTimeout(() => {
      this.hudTimer = -1;
      this.hudDim = true;
    }, 4000);
  }

  private leaveStreaming(): void {
    if (!this.streaming) return;
    EventLog.append('stream', '画面结束');
    this.streaming = false;
    this.cursorTrack.visible = false;
    if (this.hudTimer >= 0) {
      clearTimeout(this.hudTimer);
      this.hudTimer = -1;
    }
    this.setImmersive(false);
  }

  // Decode a cursorImg PNG into a fresh PixelMap. Image only detects src
  // changes when the reference changes, so a new instance is required.
  private async decodeSprite(sprite: CursorSprite): Promise<void> {
    try {
      const bytes: Uint8Array = new Uint8Array(sprite.png);
      const source: image.ImageSource = image.createImageSource(bytes.buffer as ArrayBuffer);
      const pixelMap: image.PixelMap = await source.createPixelMap();
      this.spriteNw = sprite.nw;
      this.spriteNh = sprite.nh;
      this.spriteAx = sprite.ax;
      this.spriteAy = sprite.ay;
      this.cursorTrack.sprite = pixelMap;
      this.applyCursorMetrics();
      const info: image.ImageInfo = pixelMap.getImageInfoSync();
      this.cursorNote = `sprite ${info.size.width}x${info.size.height}`;
    } catch (error) {
      const err = error as BusinessError;
      this.cursorNote = `sprite 解码失败 code=${err.code}`;
      hilog.error(0x4f44, 'ODSprite', 'decode failed code=%{public}d', err.code);
    }
  }

  /**
   * Sprite size and hotspot are normalized to the video raster, so they are
   * only recomputed when the sprite or the surface geometry changes — never
   * per pointer sample.
   */
  private applyCursorMetrics(): void {
    if (this.spriteNw <= 0 || this.spriteNh <= 0) return;
    const w: number = Math.max(this.spriteNw * this.viewW, 12);
    const h: number = Math.max(this.spriteNh * this.viewH, 12);
    const t: CursorTrack = this.cursorTrack;
    t.w = w;
    t.h = h;
    t.ox = this.spriteAx * w;
    t.oy = this.spriteAy * h;
  }

  private onCursorPosition(x: number, y: number, visible: boolean): void {
    // Property writes on an @Observed object: the overlay updates itself and
    // this page's build() is not re-executed.
    const t: CursorTrack = this.cursorTrack;
    t.x = x;
    t.y = y;
    t.visible = visible;
    const now: number = Date.now();
    if (now - this.cursorLogAt > 1000) {
      this.cursorLogAt = now;
      hilog.info(0x4f44, 'ODCursor',
        'pos x1000=%{public}d y1000=%{public}d visible=%{public}d',
        Math.round(x * 1000), Math.round(y * 1000), visible ? 1 : 0);
    }
  }

  // A receiver should be discoverable and listening as soon as it opens.
  private async autoStart(): Promise<void> {
    if (this.autoStarted) return;
    this.autoStarted = true;
    const context = getContext(this) as common.UIAbilityContext;
    this.mdnsState = await this.mdns.register(context, this.settings.deviceName);
    EventLog.append('mdns', `注册 ${this.mdnsState.serviceName} ` +
      `${this.mdnsState.registered ? '成功' : '失败 ' + this.mdnsState.message}`);
    await this.startSession();
    this.probeNote = `自动启动: mDNS ${this.mdnsState.registered ? 'OK' : 'FAIL'}`;
  }

  private async startSession(): Promise<void> {
    if (this.surfaceId.length === 0) {
      this.probeNote = 'XComponent surface 尚未就绪';
      return;
    }
    const context = getContext(this) as common.UIAbilityContext;
    // The decoder is created at the panel's raster. This used to be the
    // bring-up mock's 1152x2288, which configured the hardware decoder for a
    // portrait 2.2:1 raster while the live stream was 1152x516 — the codec
    // renegotiated on output but the queue never drained. A real streamConfig
    // replaces these dimensions once it arrives (onStreamConfig).
    // The decoder is NOT created here: streamConfig has not arrived yet, and
    // configuring the codec for a guessed raster (the bring-up mock's
    // 1152x2288 against a live 1152x516) left it renegotiating while the
    // queue grew without ever draining. init happens on the first frame,
    // after streamConfig has set streamWidth/Height.
    this.decoderW = 0;
    this.decoderH = 0;
    this.decodeStarted = false;
    const installId: string = await DeviceIdentity.get(context);
    // P4: hello.device reflects the editable name; empty keeps 'HarmonyOS'.
    this.session.setDeviceName(this.settings.deviceName);
    this.sessionState = await this.session.start(
      9000, installId, (frame: Uint8Array) => {
        if (!this.decodeStarted) {
          const ok: boolean = this.ensureDecoder();
          if (!ok) return;
          this.decodeStarted = true;
          // Queue the frame before start(): a live start() with an empty
          // pending queue spins until the next OnNeedInput.
          this.decoder.pushFrame(frame);
          const started: number = this.decoder.start();
          this.probeNote = started === 0
            ? `首帧到达，解码器已启动 ${this.decoderW}×${this.decoderH}`
            : `解码器启动失败 rc=${started}`;
          return;
        }
        this.decoder.pushFrame(frame);
      },
      (sprite: CursorSprite) => { this.decodeSprite(sprite); },
      (x: number, y: number, visible: boolean) => {
        this.onCursorPosition(x, y, visible);
      });
    this.probeNote = this.sessionState.lastMessage;
    EventLog.append('session', `监听 9000：${this.sessionState.lastMessage}`);
    if (this.statsTimer < 0) {
      // 250ms rebuilt the whole page four times a second (both @State
      // sessionState and @State stats are assigned in refreshStats), which
      // competes with 120Hz cursor UDP callbacks for the JS thread. Halving
      // that churn keeps the overlay readable and the pointer smoother.
      this.statsTimer = setInterval(() => this.refreshStats(), 500);
    }
  }

  private async stopSession(): Promise<void> {
    EventLog.append('session', '停止监听与解码');
    // P1: every session teardown releases a posted press before the socket
    // goes away, so the Mac never keeps isDown=true after a restart/exit.
    this.gestures.cancel();
    await this.session.stop();
    this.decodeStarted = false;
    this.decoder.stop();
    this.decoder.reset();
    if (this.statsTimer >= 0) {
      clearInterval(this.statsTimer);
      this.statsTimer = -1;
    }
    this.sessionState = this.session.snapshot();
    this.stats = this.decoder.getStats();
  }

  /**
   * The exit affordance. `closing` first so the Mac ends the session instead
   * of treating it as a dropped cable and redialing; then drop discovery so
   * it cannot find us again until the user resumes.
   */
  private async pauseAndExit(): Promise<void> {
    this.gestures.cancel();
    this.paused = true;
    this.leaveStreaming();
    this.session.sendClosing();
    await new Promise<void>((resolve) => setTimeout(() => resolve(), 120));
    await this.stopSession();
    this.mdns.unregister();
    this.mdnsState = {
      registered: false, serviceType: '_opensidecar._tcp',
      serviceName: this.mdnsState.serviceName, message: '已暂停广播'
    };
    this.cursorTrack.visible = false;
    this.probeNote = '已退出显示，点击「继续显示」重新接受连接';
    EventLog.append('session', '用户退出显示，广播已注销');
  }

  private async resume(): Promise<void> {
    this.paused = false;
    const context = getContext(this) as common.UIAbilityContext;
    this.mdnsState = await this.mdns.register(context, this.settings.deviceName);
    await this.startSession();
    this.probeNote = '已恢复广播，等待电脑连接';
    EventLog.append('session', '恢复广播与监听');
  }

  // ---------- debug console (POC 探针) ----------

  private debugProbeHevc(): void {
    this.hevcSupported = this.decoder.probeHevcSupport();
    this.debugNote = `HEVC 解码器: ${this.hevcSupported ? '存在' : '不存在'}`;
  }

  private async debugRegister(): Promise<void> {
    const context = getContext(this) as common.UIAbilityContext;
    this.mdnsState = await this.mdns.register(context, this.settings.deviceName);
    this.debugNote = `mDNS 注册: ${this.mdnsState.message}`;
  }

  private async debugUnregister(): Promise<void> {
    const note: string = await this.mdns.unregister();
    this.mdnsState = {
      registered: false,
      serviceType: this.mdnsState.serviceType,
      serviceName: this.mdnsState.serviceName,
      message: note
    };
    this.debugNote = `mDNS 注销: ${note}`;
  }

  /** Parse the bundled Annex B sample into access units (no decode). */
  private debugLoadStream(): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const bytes: Uint8Array = context.resourceManager.getRawFileContentSync(STREAM_FILE);
      this.streamAus = this.decoder.loadStream(bytes);
      this.debugNote = `码流 ${bytes.length} 字节，拆出 ${this.streamAus} 个访问单元`;
    } catch (error) {
      const err = error as Error;
      this.debugNote = `加载码流失败: ${err.message}`;
    }
  }

  /**
   * Local replay: proves decoder + surface independently of the network.
   * The surface can only belong to one decoder, so the live session is
   * dropped first (mDNS stays advertised — the Mac redials on exit).
   *
   * Order matters in the native decoder: init() is a no-op once a codec
   * exists, loadStream() clears the pending queue, and start() pulls from
   * that queue — so init → loadStream → start.
   */
  private async startReplay(): Promise<void> {
    if (this.replaying) return;
    if (this.surfaceId.length === 0) {
      this.debugNote = 'surface 尚未就绪';
      return;
    }
    await this.stopSession();
    const rc: number = this.decoder.init(this.surfaceId, STREAM_WIDTH, STREAM_HEIGHT);
    if (rc !== 0) {
      this.debugNote = `init 失败 rc=${rc}`;
      return;
    }
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const bytes: Uint8Array = context.resourceManager.getRawFileContentSync(STREAM_FILE);
      this.streamAus = this.decoder.loadStream(bytes);
    } catch (error) {
      const err = error as Error;
      this.debugNote = `加载码流失败: ${err.message}`;
      this.decoder.reset();
      return;
    }
    const started: number = this.decoder.start();
    if (started !== 0) {
      this.debugNote = `start 失败 rc=${started}`;
      this.decoder.reset();
      return;
    }
    this.replaying = true;
    this.cursorTrack.visible = false;
    this.hudDim = false;
    if (this.hudTimer >= 0) clearTimeout(this.hudTimer);
    this.hudTimer = setTimeout(() => {
      this.hudTimer = -1;
      this.hudDim = true;
    }, 4000);
    this.debugNote = `回放中：${this.streamAus} 个访问单元`;
    this.startStatsTimer();
  }

  private async stopReplay(): Promise<void> {
    if (!this.replaying) return;
    this.replaying = false;
    this.decoder.stop();
    this.decoder.reset();
    this.stopStatsTimer();
    this.stats = this.decoder.getStats();
    this.debugNote = '回放已停止';
    if (!this.paused) {
      await this.startSession();
    }
  }

  private async restartSession(): Promise<void> {
    if (this.replaying) {
      await this.stopReplay();
    } else {
      await this.stopSession();
      await this.startSession();
    }
    this.debugNote = '会话已重启';
  }

  private startStatsTimer(): void {
    this.stopStatsTimer();
    this.statsTimer = setInterval(() => {
      this.stats = this.decoder.getStats();
      this.logFrameHealth();
    }, 250);
  }

  /**
   * One line every 5s: video frames in, frames rendered, decode errors. This
   * is the only way to tell "the Mac stopped sending" from "we stopped
   * decoding": the cursor rides its own channel, so a frozen picture still
   * shows a moving pointer — which reads as "the window I dragged over never
   * appears" rather than "video is dead".
   */
  private logFrameHealth(): void {
    this.frameTicks++;
    if (this.frameTicks % 20 !== 0) return;
    const frames: number = this.sessionState.videoFrames;
    const rendered: number = this.stats.framesRendered;
    const inDelta: number = frames - this.lastFramesSeen;
    const outDelta: number = rendered - this.lastRenderedSeen;
    this.lastFramesSeen = frames;
    this.lastRenderedSeen = rendered;
    if (!this.streaming && !this.replaying) return;
    hilog.info(0x4f44, 'ODVideo',
      'in+%{public}d/s render+%{public}d/s errors=%{public}d stalled=%{public}d',
      Math.round(inDelta / 5), Math.round(outDelta / 5),
      this.stats.decodeErrors, inDelta === 0 ? 1 : 0);
    // P3: PROTOCOL.md 6.1 `stats` — free-form receiver telemetry for the
    // sender's log, on the same 5s cadence as the local health line.
    if (!this.replaying) {
      this.session.sendStats(this.stats.avgMs, this.stats.p95Ms,
        this.stats.decodeErrors, this.stats.framesRendered,
        this.sessionState.cursorRate, this.probeNote);
    }
    // A live sender at 60fps cannot be silent for 5s. Ask for an IDR once so
    // a decoder that lost its reference chain recovers by itself.
    if (inDelta === 0 && !this.replaying) {
      this.session.sendKeyframeRequest();
      this.debugNote = '5s 无新帧，已自动请求关键帧';
    }
  }

  private stopStatsTimer(): void {
    if (this.statsTimer >= 0) {
      clearInterval(this.statsTimer);
      this.statsTimer = -1;
    }
  }

  // ---------- recent hosts ----------

  private loadRecentHosts(): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const store = preferences.getPreferencesSync(context, { name: 'opendisplay_ui' });
      const raw: string = store.getSync('recentHosts', '') as string;
      if (raw.length > 0) {
        this.recentHosts = raw.split(',').filter((s: string) => s.length > 0);
      }
    } catch (error) {
      // preferences unavailable: the list simply stays empty
    }
  }

  private rememberHost(peer: string): void {
    const host: string = peer.split(':')[0];
    if (host.length === 0 || host === 'connecting...' || host === 'unknown peer') return;
    if (this.recentHosts.includes(host)) return;
    this.recentHosts = [host, ...this.recentHosts].slice(0, 4);
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const store = preferences.getPreferencesSync(context, { name: 'opendisplay_ui' });
      store.putSync('recentHosts', this.recentHosts.join(','));
      store.flush();
    } catch (error) {
      // best effort
    }
  }

  // ---------- settings (P4) ----------

  /** Persist the edited name and re-announce identity on both channels. */
  private async applyDeviceName(): Promise<void> {
    const name: string = AppPrefs.normaliseName(this.deviceNameDraft);
    this.deviceNameDraft = name;
    this.settings.deviceName = name;
    const context = getContext(this) as common.UIAbilityContext;
    AppPrefs.save(context, this.settings);
    // hello.device changes -> re-hello (PROTOCOL.md 6.1); mDNS serviceName
    // changes -> re-register so the sender discovers the new identity.
    this.session.setDeviceName(name);
    await this.mdns.unregister();
    this.mdnsState = await this.mdns.register(context, name);
    this.probeNote = this.mdnsState.registered
      ? (name.length > 0
        ? `设备名已设为 ${name}，已重新广播`
        : '设备名已恢复默认，已重新广播')
      : `设备名已保存，但重新广播失败：${this.mdnsState.message}`;
    EventLog.append('settings', `设备名改为 ${name.length > 0 ? name : '默认'}，` +
      `重新广播 ${this.mdnsState.registered ? '成功' : '失败'}`);
  }

  private setAnalytics(on: boolean): void {
    this.showAnalytics = on;
    this.settings.showAnalytics = on;
    const context = getContext(this) as common.UIAbilityContext;
    AppPrefs.save(context, this.settings);
    EventLog.append('settings', `性能叠层 ${on ? '开启' : '关闭'}`);
  }

  /** About links. ACTION_VIEW_DATA = 'ohos.want.action.viewData' is confirmed
   *  present in the bundled SDK (@ohos.ability.wantConstant.d.ts:195). */
  private openUrl(url: string): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const want: Want = {
        action: 'ohos.want.action.viewData',
        entities: ['entity.system.default'],
        uri: url
      };
      context.startAbility(want).catch(() => {});
    } catch (error) {
      // no browser / not allowed: the URL stays visible as text
    }
  }

  // ---------- touch ----------

  /**
   * PROTOCOL.md 6.1 / 7: touch x/y are normalized over the video raster.
   * Scroll deltas are video pixels with natural-scrolling sign.
   */
  /** One expanding ring at the touch point; see CursorTrack.rippleOpacity. */
  private pulseTouch(x: number, y: number): void {
    this.cursorTrack.rippleX = x;
    this.cursorTrack.rippleY = y;
    this.cursorTrack.rippleScale = 0.45;
    this.cursorTrack.rippleOpacity = 0.85;
    animateTo({ duration: 340, curve: Curve.EaseOut }, () => {
      this.cursorTrack.rippleScale = 1.6;
      this.cursorTrack.rippleOpacity = 0;
    });
  }

  /** ArkUI vp -> wire point. Coordinates are taken ONLY from event.touches. */
  private pointOf(t: TouchObject): GesturePoint {
    return {
      px: t.x, py: t.y,
      nx: t.x / this.viewW, ny: t.y / this.viewH
    };
  }

  /** A lift that arrives with no usable touch falls back to the last known vp. */
  private lastPoint(): GesturePoint {
    return {
      px: this.lastTouchX, py: this.lastTouchY,
      nx: this.lastTouchX / this.viewW, ny: this.lastTouchY / this.viewH
    };
  }

  /** Centroid of all fingers currently down (two-finger scroll). */
  private centroidOf(all: TouchObject[]): GesturePoint {
    let px: number = 0;
    let py: number = 0;
    for (let i = 0; i < all.length; i++) {
      px += all[i].x;
      py += all[i].y;
    }
    px /= all.length;
    py /= all.length;
    return { px: px, py: py, nx: px / this.viewW, ny: py / this.viewH };
  }

  /** Screen vp per video pixel (PROTOCOL.md 7: scroll dx/dy are video pixels). */
  private videoScale(): number {
    const w: number = this.sessionState.streamWidth;
    return w > 0 && this.viewW > 0 ? this.viewW / w : 1;
  }

  /**
   * True once every finger is off the glass. On this ArkUI build event.touches
   * still lists the lifting finger on Up, so the id comparison — not the array
   * length — decides. changedTouches is used for identity only: its x/y can
   * be 0, which normalises to the Mac menu bar.
   */
  private allFingersGone(all: TouchObject[], changed: TouchObject[]): boolean {
    if (all.length === 0) return true;
    for (let i = 0; i < all.length; i++) {
      let lifted: boolean = false;
      for (let j = 0; j < changed.length; j++) {
        if (all[i].id === changed[j].id) {
          lifted = true;
          break;
        }
      }
      if (!lifted) return false;
    }
    return true;
  }

  /** Primary finger = the one that started the press, else the first. */
  private primaryOf(all: TouchObject[], changed: TouchObject[]): TouchObject | null {
    if (all.length === 0) return null;
    for (let i = 0; i < all.length; i++) {
      if (all[i].id === this.primaryTouchId) return all[i];
    }
    if (changed.length > 0) {
      for (let i = 0; i < all.length; i++) {
        if (all[i].id === changed[0].id) return all[i];
      }
    }
    return all[0];
  }

  /**
   * Map ArkUI TouchEvent -> TouchGestures (upstream TouchGestures.kt port).
   *
   * P1 contract: the only path that may leave a press open is a normal
   * down/move/up sequence. Every other path — system Cancel, page hide,
   * session stop, streaming ending — calls gestures.cancel(), which emits
   * `cancelled` for any posted `began`. No 50ms timers, no invented
   * move-before-down: the reference implementation has neither.
   */
  private handleTouch(event: TouchEvent): void {
    if (!this.streaming) {
      // P1: streaming ended while a finger was down — release the Mac button.
      this.gestures.cancel();
      return;
    }
    // Coordinates ONLY from event.touches. changedTouches x/y can be 0 here,
    // and (0,0) normalises to the Mac menu bar — that is why tapping WeChat's
    // settings used to open the top-left 微信 menu instead.
    const all = event.touches;
    const changed = event.changedTouches;
    if (all.length === 0 && changed.length === 0) return;

    if (event.type === TouchType.Cancel) {
      // The system cancelled the gesture. A posted press must be retracted.
      this.gestures.cancel();
      return;
    }

    if (event.type === TouchType.Up) {
      const gone: boolean = this.allFingersGone(all, changed);
      // The lifting finger's coordinates still live in event.touches on this
      // build. If touches is empty, fall back to the last known vp — never
      // read changedTouches x/y (0 = menu bar).
      let lift: GesturePoint = this.lastPoint();
      for (let i = 0; i < all.length; i++) {
        if (changed.length === 0 || all[i].id === changed[0].id) {
          lift = this.pointOf(all[i]);
          break;
        }
      }
      if (all.length > 0) {
        this.lastTouchX = lift.px;
        this.lastTouchY = lift.py;
      }
      if (gone) {
        this.gestures.up(lift);
        this.primaryTouchId = -1;
      } else {
        // One finger left but others remain: re-seed the scroll centroid.
        this.gestures.pointerUp();
      }
      return;
    }

    if (event.type === TouchType.Down) {
      const count: number = all.length;
      if (count >= 2) {
        // A further finger landed. pointerDown retracts an already-posted
        // press and puts the cursor on the gesture once (upstream #188).
        this.gestures.pointerDown(count, this.centroidOf(all));
      } else if (count === 1) {
        // down() itself retracts a stale press (hardening), so a lost Up from
        // a previous gesture can never wedge the Mac.
        const f: TouchObject = all[0];
        this.primaryTouchId = f.id;
        this.lastTouchX = f.x;
        this.lastTouchY = f.y;
        this.gestures.down(this.pointOf(f));
        // Immediate local acknowledgement: the Mac's frame for this tap can
        // be a second out (ScreenCaptureKit is change-driven), and a tap that
        // shows nothing reads as "the screen is dead".
        this.pulseTouch(f.x / this.viewW, f.y / this.viewH);
      }
      return;
    }

    if (event.type === TouchType.Move) {
      const primary: TouchObject | null = this.primaryOf(all, changed);
      if (primary === null) return;
      this.lastTouchX = primary.x;
      this.lastTouchY = primary.y;
      this.gestures.move(all.length, this.pointOf(primary),
        this.centroidOf(all), this.videoScale());
    }
  }

  // Press/slop/hold logic now lives in protocol/TouchGestures.ets (P2), where
  // it is unit-tested against upstream TouchGesturesTest.kt. This page only
  // translates ArkUI TouchEvent into its six input calls, and guarantees that
  // every abnormal exit reaches cancel().

  private sendTouchLogged(phase: string, nx: number, ny: number): void {
    hilog.info(0x4f44, 'ODTouch', '>%{public}s %{public}s %{public}s',
      phase, nx.toFixed(4), ny.toFixed(4));
    this.session.sendTouch(phase, nx, ny);
  }

  // ---------- builders ----------



  /**
   * Streaming chrome: one fading info pill, nothing else.
   *
   * There is deliberately no exit button. The official iOS receiver is a pure
   * full-screen surface too — leaving is a system gesture (swipe up to the
   * home screen), which `onPageHide` turns into `sleeping` + press release;
   * `aboutToDisappear` sends the final `closing` + teardown. A
   * floating ✕ also sat right where the Mac puts its own window controls, so
   * it swallowed taps meant for the far machine.
   */
  @Builder
  StreamingHud() {
    // Info pill, top-left. Transparent to touch so taps reach the Mac.
    Row() {
      Column()
        .width(6).height(6).borderRadius(3)
        .backgroundColor('#3BC98A')
        .margin({ right: 7 })
      Text(this.replaying ? '本地回放'
        : `${this.sessionState.streamWidth}×${this.sessionState.streamHeight}`)
        .fontSize(11)
        .fontColor('#D8D8E2')
      Text(this.replaying ? '' : `${this.sessionState.streamFps}fps`)
        .fontSize(11)
        .fontColor('#8A8A99')
        .margin({ left: 6 })
    }
    .padding({ left: 10, right: 12, top: 5, bottom: 5 })
    .backgroundColor('#000000A6')
    .borderRadius(12)
    .position({ x: 12, y: 10 })
    .opacity(this.hudDim ? 0.18 : 1)
    .animation({ duration: 400, curve: Curve.EaseOut })
    .hitTestBehavior(HitTestMode.Transparent)
  }

  /**
   * P4 showAnalytics: the official "Performance overlay". Values come from
   * the sender's `ping` health counters (PROTOCOL.md 6.2 / 8.2) plus our own
   * decoder stats. Transparent to touch so it never eats a tap meant for Mac.
   */
  @Builder
  PerfOverlay() {
    Column() {
      Text(`cap ${this.sessionState.capFps ?? 0} fps   enc/net drops ` +
        `${this.sessionState.encDrops ?? 0}/${this.sessionState.netDrops ?? 0}`)
        .fontSize(10)
        .fontColor('#D8D8E2')
      Text(`input p50/p95 ${this.sessionState.inp50 ?? 0}/${this.sessionState.inp95 ?? 0} ms` +
        `   decode p95 ${this.stats.p95Ms.toFixed(1)} ms`)
        .fontSize(10)
        .fontColor('#D8D8E2')
        .margin({ top: 2 })
      Text(`cursor ${this.sessionState.cursorRate}/s   pending ${this.sessionState.pending ?? 0}`)
        .fontSize(10)
        .fontColor('#D8D8E2')
        .margin({ top: 2 })
      Text(`画面年龄 ${this.frameAgeMs()} ms   cap→到达 ${this.sessionState.capAgeAvgMs.toFixed(0)} ms`)
        .fontSize(10)
        .fontColor('#FFD479')
        .margin({ top: 2 })
      Text(`enc/net ${this.sessionState.encodeMs.toFixed(0)}/${this.sessionState.netMs.toFixed(0)} ms` +
        `   feed ${this.stats.avgFeedLagMs.toFixed(1)}  render ${this.stats.avgRenderMs.toFixed(1)}`)
        .fontSize(10)
        .fontColor('#D8D8E2')
        .margin({ top: 2 })
      Text(`codec 回调 ${this.stats.avgCallbackMs.toFixed(1)} ms (max ${this.stats.maxCallbackMs.toFixed(0)})` +
        `   stamp ${this.sessionState.telemetryFrames}`)
        .fontSize(10)
        .fontColor('#D8D8E2')
        .margin({ top: 2 })
    }
    .padding({ left: 10, right: 12, top: 6, bottom: 6 })
    .backgroundColor('#000000A6')
    .borderRadius(10)
    .position({ x: 12, y: 42 })
    .hitTestBehavior(HitTestMode.Transparent)
  }

  @Builder
  DiagSection(title: string) {
    Text(title)
      .fontSize(12.5)
      .fontWeight(FontWeight.Medium)
      .fontColor($r('app.color.od_text_2'))
      .width('100%')
      .margin({ top: 20, bottom: 8 })
      .padding({ left: 4 })
  }

  /**
   * Title bar, styled after the HarmonyOS system title bar in the design
   * mockup: a chevron back affordance, a 17fp medium title, and a trailing
   * "完成" action in the system accent blue. Kept as a custom bar rather than
   * NavDestination.menus() so the exact visual (and the two tap targets) is
   * identical across API levels; the OS edge-swipe still works from both
   * screen edges independently.
   */
  @Builder
  PanelHeader(title: string, showBack: boolean, collapsible: boolean = false) {
    Row() {
      if (showBack) {
        Button() {
          Text('‹')
            .fontSize(28)
            .fontColor($r('app.color.od_accent'))
        }
        .type(ButtonType.Normal)
        .backgroundColor(Color.Transparent)
        .width(40)
        .height(40)
        .margin({ left: -8 })
        .onClick(() => { this.closeTopPanel(); })
      }
      Text(title)
        .fontSize(17)
        .fontWeight(FontWeight.Medium)
        .fontColor($r('app.color.od_text_1'))
        .margin({ left: showBack ? 4 : 0 })
        // The design's titleMode(Free): the bar title fades in only after the
        // large title has scrolled away. Sub-pages keep it always visible.
        .opacity(collapsible ? (this.titleCollapsed ? 1 : 0) : 1)
        .animation({ duration: 180, curve: Curve.EaseInOut })
      Blank()
      Button('完成')
        .fontSize(15)
        .fontColor($r('app.color.od_accent'))
        .backgroundColor(Color.Transparent)
        .padding({ left: 12, right: 0, top: 8, bottom: 8 })
        .onClick(() => { this.pathStack.clear(true); })
    }
    .width('100%')
    .height(44)
  }

  /** An iOS Form footer / Android preference footer line. */
  @Builder
  SettingsHint(text: string) {
    Row() {
      Text('•')
        .fontSize(12)
        .fontColor(ACCENT)
        .margin({ right: 8, top: 2 })
      Text(text)
        .fontSize(12)
        .fontColor(TEXT_DIM)
        .lineHeight(18)
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .margin({ top: 6 })
  }

  /**
   * The official SettingsView (iOS/OpenSidecarPhoneApp.swift:336) and
   * SettingsDialog (Android/.../SettingsDialog.kt:71). Section order, rows
   * and footer copy follow Android strings.xml, which is the iOS wording minus
   * App Store and Metal-only items. It is a sheet over the stream, not a
   * router page, so the video keeps running underneath.
   */
  /**
   * Settings page, matching design/settings-redesign-nav.html: a 30fp
   * immersive title, a status hero card, then four semantic groups (设备 /
   * 诊断 / 连接与帮助 / 关于) as 16vp-radius cards. Section order and copy
   * follow the official Android strings.xml. Visual token come from
   * resources color.json so light/dark switch automatically.
   */
  @Builder
  SettingsPanel() {
    Column() {
      this.PanelHeader('设置', false, true)

      Scroll(this.titleScroller) {
        Column() {
          // NavDestination has no titleMode(Free). Emulate the collapsing
          // large title: the block shrinks to zero and fades as the user
          // scrolls past the hysteresis threshold; PanelHeader fades its own
          // title in at the same moment. Height/opacity animate, no layout
          // thrash on every scroll frame.
          Column() {
            Text('设置')
              .fontSize(30)
              .fontWeight(FontWeight.Bold)
              .fontColor($r('app.color.od_text_1'))
              .width('100%')
              .padding({ left: 4 })
          }
          .height(this.titleCollapsed ? 0 : 46)
          .opacity(this.titleCollapsed ? 0 : 1)
          .clip(true)
          .margin({ top: this.titleCollapsed ? 0 : 8, bottom: this.titleCollapsed ? 0 : 16 })
          .animation({ duration: 180, curve: Curve.EaseInOut })

          // ---- Status hero card ----
          StatusHero({
            connected: this.sessionState.connected,
            listening: this.sessionState.listening,
            streamText: this.sessionState.streamWidth > 0
              ? `${this.sessionState.streamWidth}×${this.sessionState.streamHeight}`
              : '—'
          })

          // ---- 设备 ----
          SettingsGroup({
            title: '设备',
            footer: '设备名称显示在电脑端的设备列表中；修改后重新广播。'
          }) {
            DeviceNameField({
              name: this.deviceNameDraft,
              onSave: (raw: string) => {
                this.deviceNameDraft = raw;
                this.applyDeviceName();
              }
            })
            SettingItem({
              icon: 'perf', tone: 'teal', title: '性能叠层',
              subtitle: '显示 FPS、码率、解码耗时与延迟',
              trailing: 'toggle', toggleOn: this.showAnalytics,
              showDivider: false,
              onToggle: (on: boolean) => { this.setAnalytics(on); }
            })
          }

          // ---- 诊断 ----
          SettingsGroup({
            title: '诊断',
            footer: '日志只记录连接事件，不含画面内容，也不会离开本设备。'
          }) {
            SettingItem({
              icon: 'log', tone: 'violet', title: '连接日志',
              subtitle: '会话、重启与解码故障',
              onTap: () => { this.openLog(); }
            })
            SettingItem({
              icon: 'metrics', tone: 'orange', title: '详细指标',
              subtitle: '分段延迟、几何与光标量',
              showDivider: false,
              onTap: () => { this.openMetrics(); }
            })
          }

          // ---- 连接与帮助 ----
          SettingsGroup({
            title: '连接与帮助',
            footer: 'WiFi 模式需要「本地网络」权限；USB 模式不需要。'
          }) {
            SettingItem({
              icon: 'usb', tone: 'blue', title: 'USB 连接',
              subtitle: '插上数据线并打开电脑端应用',
              trailing: 'none',
              onTap: () => {
                this.showHelp('USB 连接',
                  '用数据线把设备连到 Mac，并在 Mac 上打开 OpenDisplay。' +
                  '插上线后会自动通过数据线连接，延迟最低；USB 模式不需要本地网络权限。');
              }
            })
            SettingItem({
              icon: 'wifi', tone: 'teal', title: 'WiFi 连接',
              subtitle: '同一网络下由电脑端选择本设备',
              trailing: 'none',
              onTap: () => {
                this.showHelp('WiFi 连接',
                  '确保设备和 Mac 在同一网络，然后在电脑端 OpenDisplay 的 WiFi 设备列表中选择本机。' +
                  '首次使用需要授予「本地网络」权限。');
              }
            })
            SettingItem({
              icon: 'rotate', tone: 'orange', title: '旋转与触控',
              subtitle: '旋转作竖向第二显示器；轻点、拖动、双指滚动',
              trailing: 'none',
              onTap: () => {
                this.showHelp('旋转与触控',
                  '把设备旋转到需要的方向，即可作为横向或竖向的第二显示器。' +
                  '在画面上轻点等同鼠标左键，拖动移动光标，双指上下滚动等同鼠标滚轮。');
              }
            })
            SettingItem({
              icon: 'monitor', tone: 'violet', title: '获取电脑端应用',
              subtitle: 'opendisplay.app',
              showDivider: false,
              onTap: () => { this.openUrl('https://opendisplay.app'); }
            })
          }

          // ---- 关于 ----
          SettingsGroup({
            title: '关于',
            footer: 'GPL-3.0 · 基于 peetzweg/opendisplay 协议实现'
          }) {
            InfoRow({ label: '版本', value: '1.0.0', rowHeight: 44, showDivider: false })
            InfoRow({ label: '上游项目', value: 'peetzweg / opendisplay',
              rowHeight: 44, showDivider: false })
            SettingItem({
              title: 'OpenDisplay.app', rowHeight: 48, showDivider: true,
              onTap: () => { this.openUrl('https://opendisplay.app'); }
            })
            SettingItem({
              title: 'GitHub 仓库', rowHeight: 48, showDivider: false,
              onTap: () => { this.openUrl('https://github.com/peetzweg/opendisplay'); }
            })
          }
        }
        .width('100%')
        .padding({ left: 12, right: 12, bottom: 40 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .onScroll(() => { this.onTitleScroll(); })
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.od_page'))
  }

  /** Connection log, styled after the design mockup's 连接日志 page. */
  @Builder
  LogPanel() {
    Column() {
      this.PanelHeader('连接日志', true)

      Scroll() {
        Column() {
          Text('连接日志')
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.od_text_1'))
            .width('100%')
            .margin({ top: 8, bottom: 16 })
            .padding({ left: 4 })

          Row() {
            Button('复制')
              .fontSize(13)
              .height(36)
              .backgroundColor($r('app.color.od_card'))
              .fontColor($r('app.color.od_accent'))
              .borderRadius(10)
              .onClick(() => { this.copyLog(); })
            Button('清空')
              .fontSize(13)
              .height(36)
              .backgroundColor($r('app.color.od_card'))
              .fontColor($r('app.color.od_accent'))
              .borderRadius(10)
              .margin({ left: 8 })
              .onClick(() => { this.clearLog(); })
            Text(this.logNote)
              .fontSize(11)
              .fontColor($r('app.color.od_text_3'))
              .layoutWeight(1)
              .textAlign(TextAlign.End)
          }
          .width('100%')
          .margin({ bottom: 12 })

          Column() {
            Scroll(this.logScroller) {
              // Left-aligned, oldest line on top / newest at the bottom:
              // EventLog.read() is already chronological. The old layout let
              // the outer Column's default Center alignment squeeze this
              // Scroll to text width, so the whole log looked centred.
              Text(this.logText.length > 0 ? this.logText : '还没有日志。')
                .fontSize(11)
                .fontFamily('monospace')
                .fontColor($r('app.color.od_text_2'))
                .lineHeight(18)
                .textAlign(TextAlign.Start)
                .width('100%')
                .padding(12)
            }
            .width('100%')
            .layoutWeight(1)
            .scrollBar(BarState.Off)
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .height(this.rootH > 400 ? this.rootH - 250 : 380)
          .backgroundColor($r('app.color.od_card'))
          .borderRadius(16)

          Text('日志保存在内存，退出应用即清除。')
            .fontSize(11)
            .fontColor($r('app.color.od_text_3'))
            .margin({ top: 8 })
            .padding({ left: 4 })
        }
        .width('100%')
        .padding({ left: 12, right: 12, bottom: 40 })
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.od_page'))
  }

  /**
   * Extra POC read-only metrics. Not part of the official SettingsView —
   * upstream has a connection *log* here — but everything built during
   * bring-up stays reachable behind its own row.
   */
  @Builder
  MetricsPanel() {
    Column() {
      this.PanelHeader('详细指标', true)

      Scroll() {
        Column() {
          Text('详细指标')
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.od_text_1'))
            .width('100%')
            .margin({ top: 8, bottom: 16 })
            .padding({ left: 4 })

          // All read-only rows sit on one white card (design mockup .gcard).
          Column() {
          // ---- 诊断：原有只读指标全部保留 ----
          this.DiagSection('服务发现')
          InfoRow({ label: '类型', value: this.mdnsState.serviceType })
          InfoRow({ label: '名称', value: this.mdnsState.serviceName })
          InfoRow({ label: '状态', value: this.mdnsState.registered ? '广播中' : '未广播' })
          InfoRow({ label: '设备 ID', value: this.sessionState.helloSent ? '已上报' : '未上报' })

          this.DiagSection('连接')
          InfoRow({ label: '监听', value: this.sessionState.listening ? '端口 9000' : '未监听' })
          InfoRow({ label: '对端', value: this.sessionState.peer })
          InfoRow({ label: 'hello', value: `#${this.sessionState.helloCount}` })
          InfoRow({ label: 'welcome', value: this.sessionState.welcome })
          InfoRow({ label: '画面', value: `${this.sessionState.streamCodec} ` +
            `${this.sessionState.streamWidth}×${this.sessionState.streamHeight}` +
            `@${this.sessionState.streamFps}` })
          InfoRow({ label: '帧', value: `视频 ${this.sessionState.videoFrames} / ` +
            `控制 ${this.sessionState.controlFrames}` })

          this.DiagSection('解码')
          InfoRow({ label: '解码器', value: this.stats.codecName })
          InfoRow({ label: '状态', value: this.stats.state })
          InfoRow({ label: '输出', value: `${this.stats.width}×${this.stats.height}` })
          InfoRow({ label: '推入/渲染', value: `${this.stats.framesPushed} / ${this.stats.framesRendered}` })
          InfoRow({ label: '错误', value: `${this.stats.decodeErrors}` })
          InfoRow({ label: '延迟', value: `${this.stats.avgMs.toFixed(1)} / ` +
            `${this.stats.p95Ms.toFixed(1)} / ${this.stats.maxMs.toFixed(1)} ms` })

          this.DiagSection('延迟分段')
          InfoRow({ label: '画面年龄', value: `${this.frameAgeMs()} ms（最近一帧至今）` })
          InfoRow({ label: '采集→到达', value: `${this.sessionState.capAgeMs} ms` +
            `（均 ${this.sessionState.capAgeAvgMs.toFixed(0)}）` })
          InfoRow({ label: '编码 / 网络', value: `${this.sessionState.encodeMs} / ` +
            `${this.sessionState.netMs} ms` })
          InfoRow({ label: '喂帧 / 渲染', value: `${this.stats.avgFeedLagMs.toFixed(1)} / ` +
            `${this.stats.avgRenderMs.toFixed(1)} ms` })
          InfoRow({ label: 'codec 回调', value: `${this.stats.avgCallbackMs.toFixed(1)} ms` +
            `（max ${this.stats.maxCallbackMs.toFixed(0)}）` })
          InfoRow({ label: 'stamp 帧', value: `${this.sessionState.telemetryFrames} / ` +
            `${this.sessionState.videoFrames}` })

          this.DiagSection('几何 / 精准度')
          InfoRow({ label: '流 / 显示框', value: `${this.sessionState.streamWidth}×` +
            `${this.sessionState.streamHeight} / ${this.viewW.toFixed(0)}×${this.viewH.toFixed(0)}` })
          InfoRow({ label: '比例', value: `流 ${(this.sessionState.streamWidth /
            (this.sessionState.streamHeight > 0 ? this.sessionState.streamHeight : 1)).toFixed(3)}` +
            ` / UI ${this.videoRatio().toFixed(3)}` })
          InfoRow({ label: 'sprite 热点', value: `ax=${this.spriteAx.toFixed(2)} ` +
            `ay=${this.spriteAy.toFixed(2)} → ${this.cursorTrack.ox.toFixed(1)},` +
            `${this.cursorTrack.oy.toFixed(1)} vp` })

          this.DiagSection('光标与输入')
          InfoRow({ label: 'UDP', value: this.sessionState.cursorPort > 0
            ? `:${this.sessionState.cursorPort} ${this.sessionState.cursorUdp}` : '未绑定' })
          InfoRow({ label: '位置', value: `v=${this.sessionState.cursorV} ` +
            `x=${this.sessionState.cursorX.toFixed(2)} y=${this.sessionState.cursorY.toFixed(2)}` })
          InfoRow({ label: 'sprite', value: `收到 ${this.sessionState.spriteCount} 个` })
          InfoRow({ label: 'sprite 尺寸', value: this.cursorNote })
          InfoRow({ label: '触摸/滚动', value: `${this.sessionState.touchesSent} / ${this.sessionState.scrollsSent}` })
          InfoRow({ label: '时钟偏移', value: `${this.sessionState.clockOffsetMs} ms` })

          this.DiagSection('操作')
          Row() {
            Button('重新广播')
              .layoutWeight(1)
              .height(38)
              .fontSize(13)
              .backgroundColor($r('app.color.od_card'))
              .fontColor($r('app.color.od_accent'))
              .borderRadius(10)
              .onClick(() => { this.resume(); this.pathStack.clear(true); })
            Button('重启会话')
              .layoutWeight(1)
              .height(38)
              .fontSize(13)
              .margin({ left: 8 })
              .backgroundColor($r('app.color.od_card'))
              .fontColor($r('app.color.od_accent'))
              .borderRadius(10)
              .onClick(async () => {
                await this.stopSession();
                await this.startSession();
              })
          }
          .width('100%')
          .margin({ top: 4, bottom: 8 })

          // Entry into the POC probe console. Kept in the product panel (not
          // on the idle screen) so the everyday UI stays clean but nothing
          // that was built during bring-up becomes unreachable.
          this.DiagSection('调试')
          // A Button, not a clickable Row: inside a Scroll a plain onClick is
          // rejected by the scrollable's gesture judge ("Click gesture judge
          // reject" in the log), so the entry silently did nothing.
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Row() {
              Text('调试控制台')
                .fontSize(16)
                .fontColor($r('app.color.od_text_1'))
                .layoutWeight(1)
              Text('能力 / 回放 / 计数')
                .fontSize(12)
                .fontColor($r('app.color.od_text_3'))
              Text('›')
                .fontSize(22)
                .fontColor($r('app.color.od_text_3'))
                .margin({ left: 8 })
            }
            .width('100%')
            .padding({ left: 12, right: 12 })
          }
          .width('100%')
          .height(52)
          .backgroundColor($r('app.color.od_card'))
          .borderRadius(16)
          .onClick(() => { this.openDebug(); })

          Text(this.probeNote)
            .fontSize(11)
            .fontColor($r('app.color.od_text_3'))
            .width('100%')
            .margin({ top: 10 })

          Text(this.sessionState.lastMessage)
            .fontSize(11)
            .fontColor($r('app.color.od_text_3'))
            .width('100%')
            .margin({ top: 4, bottom: 40 })
          }
          .width('100%')
          .backgroundColor($r('app.color.od_card'))
          .borderRadius(16)
          .padding({ top: 4, bottom: 8 })
        }
        .width('100%')
        .padding({ left: 12, right: 12, bottom: 12 })
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.od_page'))
  }


  /**
   * Debug console destination. DebugConsole is a separate @Component with an
   * @Prop visible (path A toggled it); here the destination IS its visibility,
   * so it is mounted only while on top of the stack and always visible.
   */
  @Builder
  DebugDestination() {
    DebugConsole({
      visible: true,
      hevcSupported: this.hevcSupported,
      registered: this.mdnsState.registered,
      serviceName: this.mdnsState.serviceName,
      surfaceReady: this.surfaceId.length > 0,
      streamAus: this.streamAus,
      replaying: this.replaying,
      framesReceived: this.sessionState.framesReceived,
      videoFrames: this.sessionState.videoFrames,
      controlFrames: this.sessionState.controlFrames,
      cursorMsgs: this.sessionState.cursorMsgs,
      cursorRate: this.sessionState.cursorRate,
      cursorGapMs: this.sessionState.cursorGapMs,
      cursorSeq: this.sessionState.cursorSeq,
      cursorDropped: this.sessionState.cursorDropped,
      spriteCount: this.sessionState.spriteCount,
      decodePushed: this.stats.framesPushed,
      decodeRendered: this.stats.framesRendered,
      decodeErrors: this.stats.decodeErrors,
      decodeAvgMs: Math.round(this.stats.avgMs * 10) / 10,
      note: this.debugNote,
      onClose: () => { this.closeTopPanel(); },
      onProbeHevc: () => { this.debugProbeHevc(); },
      onRegister: () => { this.debugRegister(); },
      onUnregister: () => { this.debugUnregister(); },
      onLoadStream: () => { this.debugLoadStream(); },
      onStartReplay: () => { this.startReplay(); },
      onStopReplay: () => { this.stopReplay(); },
      onResendHello: () => { this.session.resendHello(); this.debugNote = '已重发 hello'; },
      onKeyframe: () => { this.session.sendKeyframeRequest(); this.debugNote = '已请求关键帧'; },
      onSendClosing: () => { this.session.sendClosing(); this.debugNote = '已发送 closing'; },
      onRestartSession: () => { this.restartSession(); }
    })
  }

  build() {
    Navigation(this.pathStack) {
      Stack({ alignContent: Alignment.Center }) {
        // Video surface. Mounted once at the stream's aspect ratio so its size
        // is the same in both states: no surface teardown when streaming starts.
        // It lives in VideoLayer so page-level state churn (the 500ms poll, the
        // HUD, the destinations) never reaches the surface node.
        VideoLayer({
          track: this.cursorTrack,
          ratio: this.videoRatio(),
          onSurfaceReady: (id: string) => {
            this.surfaceId = id;
            this.autoStart();
          },
          onBox: (w: number, h: number) => {
            if (w > 0) {
              this.viewW = w;
            }
            if (h > 0) {
              this.viewH = h;
            }
            this.applyCursorMetrics();
          },
          onTouchSurface: (event: TouchEvent) => this.handleTouch(event)
        })

        IdleView({
          paused: this.paused,
          listening: this.sessionState.listening,
          serviceName: this.mdnsState.serviceName,
          recentHosts: this.recentHosts,
          isLandscape: this.rootW > this.rootH,
          onResume: () => { this.resume(); },
          onShowSettings: () => { this.openSettings(); }
        })
          .visibility(this.streaming || this.replaying ?
            Visibility.None : Visibility.Visible)

        if (this.streaming || this.replaying) {
          this.StreamingHud()
          if (this.showAnalytics) {
            this.PerfOverlay()
          }
        }
      }
      .width('100%')
      .height('100%')
      // Full-screen layout starts at the physical top, under the visible
      // status bar. Pad the home content down by exactly the status-bar
      // height so the top looks unchanged; in streaming this is 0.
      .padding({ top: this.topInsetVp })
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#000000')
    // Stack, never Split. Auto flips to Split at >=600vp — which is any phone
    // held in landscape, not just tablets — and Split turns this page into the
    // nav-bar pane: the home Stack collapses into a 240vp column on the left
    // while the empty destination pane shows the black background. The home
    // page IS the product here, so it must always own the full window.
    .mode(NavigationMode.Stack)
    .hideTitleBar(true)                 // each destination uses its own header
    .hideNavBar(false)                  // home page stays visible at the root
    // The @Builder must be passed BY REFERENCE. Wrapping it in an arrow
    // function (as path B first did to dodge arkts-no-any-unknown) makes ArkUI
    // call it as an ordinary function instead of a builder: no UI is mounted,
    // push still succeeds, and the OS shows an empty NavDestination with only
    // its system back arrow — exactly the "blank settings page" symptom.
    // A method with fewer params is assignable to (name, param: unknown).
    .navDestination(this.DestinationBuilder)
    .onAreaChange((_old: Area, newValue: Area) => {
      const w: number = Number(newValue.width);
      const h: number = Number(newValue.height);
      if (w > 0) {
        this.rootW = w;
      }
      if (h > 0) {
        this.rootH = h;
      }
    })
  }
}
