import { bundleManager, common, ConfigurationConstant, Want } from '@kit.AbilityKit';
import { t } from '../common/I18n';
import { window } from '@kit.ArkUI';
import { display } from '@kit.ArkUI';
import { BusinessError, settings } from '@kit.BasicServicesKit';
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
import { MarkdownView } from '../view/MarkdownView';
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
const DEST_DOC_PRIVACY: string = 'doc_privacy';
const DEST_DOC_TERMS: string = 'doc_terms';
const DEST_HELP_USB: string = 'help_usb';

/**
 * 隐私政策的版次。政策改版时加一，老用户的同意记录随即失效并重新看到首启
 * 弹窗（AppPrefs 存的是"同意过的版次"，不是布尔值）。
 */
const PRIVACY_VERSION: number = 1;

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
  /**
   * Read from the installed bundle, never from a literal: the hero badge and the
   * About row both quote it, and both have to agree with AppScope/app.json5.
   */
  @State private appVersion: string = '';
  @State private appVersionCode: number = 0;
  @State private probeNote: string = '';
  @State private mdnsState: MdnsProbeState = {
    registered: false, serviceType: '-', serviceName: '-', message: ''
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
  /** 子页面（浅色/跟随主题）打开时，窗口最底层背景跟随页面底色，避免状态栏区域露出黑色底。 */
  @State private panelBackdrop: boolean = false;
  /** USB 说明页单按钮的路由依据：开发者模式是否已开启（读取系统设置项，失败按未开启处理）。 */
  @State private devOptionsOn: boolean = false;
  /** 最近一次读到的状态栏高度（vp），切回非沉浸时立即复用，避免异步回填导致的跳位。 */
  private avoidTopVp: number = 0;
  /** 当前系统栏是否处于隐藏（沉浸）状态。 */
  private systemBarsImmersive: boolean = false;
  /** 串行化 setImmersive，防止先后两次异步调用互相覆盖。 */
  private chromeSeq: number = 0;
  private win: window.Window | null = null;
  private winHooked: boolean = false;
  /** 是否有子页面在导航栈上（显式维护，不依赖 pathStack.size() 的更新时机）。 */
  private panelOpen: boolean = false;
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
  /**
   * 首启隐私闸门。未同意前：不广播 mDNS、不建 TCP、不解码 —— AppGallery
   * 首启前 30 秒的红线是"未同意前不初始化任何数据相关能力、不发业务请求"，
   * 而本应用的广播和连接恰恰是这两条，所以 gate 必须挡在 autoStart 之前，
   * 不能只做一层"看不看得见"的遮罩。
   * gateReady 用来避免读 prefs 的那一帧闪一下弹窗（老用户不该看到它）。
   */
  @State private privacyAccepted: boolean = false;
  @State private privacyGateReady: boolean = false;
  /**
   * 首启弹窗里正在阅读的那份文本（'' / 'privacy' / 'terms'）。
   * 阅读态刻意做在弹窗内部而不是 push 一个 destination：闸门是压住整页的
   * 覆盖层，任何压在它下面的 NavDestination 都会被盖住，用户点了"隐私政策"
   * 却看到白屏。自包含切换既保证读得到，也保证读完仍然回得来同意。
   */
  @State private gateDoc: string = '';
  // Debug console state (only meaningful on the debug destination).
  @State private replaying: boolean = false;
  @State private streamAus: number = 0;
  @State private debugNote: string = '';

  // Cursor overlay state. Mutated in place from the 120Hz cursor callback:
  // it lives in an @Observed object so a pointer sample re-renders only the
  // overlay's Image, not this page (see view/CursorView.ets).
  @State private cursorTrack: CursorTrack = new CursorTrack();
  @State private cursorNote: string = '';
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
    // Resolved here rather than in the field initialisers: those run before the
    // ability context exists, so getStringSync would have nothing to read from.
    this.probeNote = t($r('app.string.probe_not_probed'));
    this.cursorNote = t($r('app.string.cursor_no_sprite'));
    this.mdnsState.message = t($r('app.string.mdns_not_registered'));
    this.loadAppVersion();
    EventLog.append('app', t($r('app.string.log_app_launch')));
    this.allowRotation();
    this.loadRecentHosts();
    // P4: restore the same keys the official iOS/Android receivers use.
    const context = getContext(this) as common.UIAbilityContext;
    this.settings = AppPrefs.load(context);
    this.showAnalytics = this.settings.showAnalytics;
    this.deviceNameDraft = this.settings.deviceName;
    this.privacyAccepted = this.settings.privacyAcceptedVersion >= PRIVACY_VERSION;
    this.privacyGateReady = true;
    // One probe at startup so 调试控制台 always reports a real answer
    // instead of "never asked".
    this.hevcSupported = this.decoder.probeHevcSupport();
    // 外观状态由 syncChrome 统一推导（是否首页 + 是否串流），冷启动与
    // 进出设置页、串流切换都走同一条路径。
    this.syncChrome();
  }

  /**
   * Pull `versionName` / `versionCode` out of the installed bundle.
   *
   * Never a literal: AppScope/app.json5 is what the package filename, the
   * release tag and any issue report quote, so the two have to agree by
   * construction rather than by remembering to edit both.
   */
  private loadAppVersion(): void {
    try {
      const info = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      this.appVersion = info.versionName;
      this.appVersionCode = info.versionCode;
    } catch (err) {
      // A diagnostics page must never take the app down: show a placeholder and
      // leave the reason in hilog.
      hilog.error(0x4f44, 'ODAbout', 'getBundleInfoForSelfSync failed: %{public}s',
        JSON.stringify(err));
      this.appVersion = '-';
      this.appVersionCode = 0;
    }
  }

  /**
   * `1.2.1 (100141)` for the About row. The code is shown next to the name on
   * purpose: two builds can share a versionName while differing by versionCode,
   * and the code is what decides whether an install counts as an update.
   */
  private versionLabel(): string {
    return this.appVersionCode > 0
      ? `${this.appVersion} (${this.appVersionCode})`
      : this.appVersion;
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
    EventLog.append('closing', t($r('app.string.log_page_destroy')));
    this.session.sendClosing();
    // Let the `closing` frame flush before the socket closes. stop() is async
    // and aboutToDisappear() cannot await it; without this delay the Mac sees
    // a dropped cable and redials within seconds (same 120ms as pauseAndExit).
    setTimeout(() => { this.session.stop(); }, 120);
    this.decoder.stop();
    this.decoder.reset();
    this.mdns.stopNetworkWatch();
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
    EventLog.append('sleeping', t($r('app.string.log_page_hide')));
    this.session.sendSleeping();
    this.cursorTrack.visible = false;
  }

  /** Wake: clear any stale press. Re-hello is driven by the sender's redial. */
  onPageShow(): void {
    this.gestures.cancel();
    EventLog.append('wake', t($r('app.string.log_back_to_foreground')));
    // Coming back from the system settings is the common way to end up with a
    // new network underneath a running app; re-announce so the sender's browse
    // list catches up without a restart.
    if (this.autoStarted) {
      this.mdns.refresh();
    }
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
    if (name === DEST_HELP_USB) {
      this.refreshDevOptions();
    }
    this.pathStack.pushPathByName(name, null, true);
    this.panelOpen = true;
    // 设置/日志/帮助等页面是浅色（或跟随系统主题）的不透明页面，不能再让
    // 后台串流把状态栏一起藏掉：立刻按「有页面打开」恢复系统栏与顶部避让。
    this.syncChrome();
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
    this.panelOpen = this.pathStack.size() > 0;
    this.syncChrome();
  }

  /**
   * 同意首启协议：记下版次、撤掉闸门、这才开始广播与监听。
   * 顺序不能反 —— 先落盘再置位，否则落盘失败时用户下次进来又要重签。
   */
  private acceptPrivacy(): void {
    this.settings.privacyAcceptedVersion = PRIVACY_VERSION;
    const context = getContext(this) as common.UIAbilityContext;
    AppPrefs.save(context, this.settings);
    this.privacyAccepted = true;
    EventLog.append('app', t($r('app.string.log_privacy_accepted')));
    this.autoStart();
  }

  /**
   * 不同意：直接退出应用，不留后台。
   * 不用"关闭弹窗继续用"的写法 —— 那等于没有取得同意，反而会成为驳回理由。
   */
  private declinePrivacy(): void {
    const context = getContext(this) as common.UIAbilityContext;
    context.terminateSelf().catch(() => {});
  }

  /** 应用内打开法务文本。不跳浏览器：断网也必须读得到。 */
  private openDoc(route: string): void {
    EventLog.append('nav', route);
    this.pushDestination(route);
  }

  private openSettings(): void {
    EventLog.append('nav', t($r('app.string.log_open_settings')));
    this.pushDestination(DEST_SETTINGS);
  }

  /** USB 连接说明页：开发者模式 / USB 调试前提 + 直达设置页的按钮。 */
  private openUsbHelp(): void {
    EventLog.append('nav', t($r('app.string.usb_connection')));
    this.pushDestination(DEST_HELP_USB);
  }

  private openLog(): void {
    this.logText = EventLog.read();
    this.logNote = '';
    EventLog.append('nav', t($r('app.string.log_open_connection_log')));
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
    EventLog.append('nav', t($r('app.string.log_open_metrics')));
    this.pushDestination(DEST_METRICS);
  }

  private openDebug(): void {
    EventLog.append('nav', t($r('app.string.log_open_debug')));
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
      buttons: [{ text: t($r('app.string.got_it')), color: '#0A59F7' }]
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
      } else if (name === DEST_DOC_PRIVACY) {
        this.DocPanel(t($r('app.string.privacy_policy')), 'privacy')
      } else if (name === DEST_DOC_TERMS) {
        this.DocPanel(t($r('app.string.terms_of_service')), 'terms')
      } else if (name === DEST_HELP_USB) {
        this.UsbHelpPanel()
      } else {
        // Fail loud instead of a silent blank page: if a route name ever
        // drifts, show it so it can be read on-device.
        Column() {
          Text(t($r('app.string.page_not_found'))).fontSize(18).fontColor($r('app.color.od_text_1'))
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
      EventLog.append('nav', t($r('app.string.log_back_event'), name));
      return false;
    })
    // 从系统设置返回后刷新 USB 说明页按钮状态（用户可能刚开启了开发者模式）。
    .onShown(() => {
      if (name === DEST_HELP_USB) {
        this.refreshDevOptions();
      }
    })
    // 系统返回手势 pop、以及「完成」clear(true) 都不经过 closeTopPanel；
    // 页面藏起来后重新推导一次系统栏状态（回到首页串流时恢复沉浸）。
    .onHidden(() => {
      this.panelOpen = this.pathStack.size() > 0;
      this.syncChrome();
    })
  }

  /** Connection log -> clipboard. Official iOS/Android use a share sheet. */
  private async copyLog(): Promise<void> {
    try {
      const data: pasteboard.PasteData = pasteboard.createData(
        pasteboard.MIMETYPE_TEXT_PLAIN, this.logText.length > 0 ? this.logText : ' ');
      await pasteboard.getSystemPasteboard().setData(data);
      this.logNote = t($r('app.string.copied'));
    } catch (error) {
      this.logNote = t($r('app.string.copy_failed'));
    }
  }

  private clearLog(): void {
    EventLog.clear();
    this.logText = '';
    this.logNote = t($r('app.string.cleared'));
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

  /** 当前有 NavDestination 页面盖在首页之上（设置 / 日志 / 帮助 / 文档）。 */
  private hasPanelOpen(): boolean {
    return this.panelOpen;
  }

  /**
   * 只有「首页在显示画面」时才隐藏系统栏。设置等页面是不透明浅色页，
   * 若后台串流仍保持沉浸，状态栏会被隐藏且顶部内边距归零，标题就顶到
   * 系统栏区域里（实测截图复现）。
   */
  private wantsImmersive(): boolean {
    return (this.streaming || this.replaying) && !this.hasPanelOpen();
  }

  private syncChrome(): void {
    const immersive: boolean = this.wantsImmersive();
    if (!immersive && this.avoidTopVp > 0) {
      this.topInsetVp = this.avoidTopVp;
    }
    this.setImmersive(immersive);
  }

  /**
   * Immersive edge-to-edge in both states. The decisive detail (Huawei
   * architecture docs): navigationBarColor only tints the legacy 3-key bar —
   * the gesture strip is ALWAYS transparent and simply shows whatever the app
   * painted underneath. The fix is setWindowLayoutFullScreen(true) even when
   * idle, and add the status-bar height back as manual top padding.
   *
   * 维护「窗口全屏布局 + 系统栏显隐 + 顶部避让」这一组状态。
   *
   * - 布局两态都 setWindowLayoutFullScreen(true)，底部手势区透明透出页面底色；
   * - 串流且首页可见时隐藏系统栏（topInset=0）；
   * - 其它时候显示状态栏并从 avoidArea 读取其高度作为顶部内边距；
   * - 状态栏图标颜色跟随前景页面（首页/深色页白色，浅色页深色），
   *   否则浅色设置页上是白图标，等于看不见状态栏。
   */
  private async setImmersive(on: boolean): Promise<void> {
    const seq: number = ++this.chromeSeq;
    this.systemBarsImmersive = on;
    if (on) {
      this.topInsetVp = 0;
      this.panelBackdrop = false;
    }
    try {
      const context = getContext(this) as common.UIAbilityContext;
      let win: window.Window | null = this.win;
      if (win === null) {
        win = await window.getLastWindow(context);
        this.win = win;
        this.hookWindow(win);
      }
      if (seq !== this.chromeSeq) return;
      await win.setWindowLayoutFullScreen(true);
      if (seq !== this.chromeSeq) return;
      const bars: Array<'status' | 'navigation'> = on ? [] : ['status'];
      try {
        await win.setWindowSystemBarEnable(bars);
      } catch (error) {
        hilog.error(0x4f44, 'ODWindow', 'systemBarEnable failed: %{public}s',
          JSON.stringify(error));
      }
      if (seq !== this.chromeSeq) return;
      try {
        await win.setWindowKeepScreenOn(true);
      } catch (error) {
        // best effort
      }
      if (seq !== this.chromeSeq) return;
      if (on) {
        this.topInsetVp = 0;
      } else {
        this.refreshTopInset(win);
        const darkMode: boolean = context.config.colorMode ===
          ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
        // 首页 idle 永远是深色底；子页面跟随系统深浅色。
        const lightForeground: boolean = this.hasPanelOpen() && !darkMode;
        const contentColor: string = lightForeground ? '#E6000000' : '#FFFFFF';
        // 系统栏底色必须跟随当前页面：子页面是浅色/主题底色时，状态栏区域
        // 若仍涂深色就是一截黑条（用户反馈「顶部又是黑的」）。
        const backdrop: string = this.hasPanelOpen()
          ? (darkMode ? '#FF0E1013' : '#FFF1F3F5')
          : '#FF0A0A0D';
        this.panelBackdrop = this.hasPanelOpen();
        const props: window.SystemBarProperties = {
          statusBarColor: backdrop,
          statusBarContentColor: contentColor,
          navigationBarColor: backdrop,
          navigationBarContentColor: contentColor
        };
        try {
          await win.setWindowSystemBarProperties(props);
        } catch (error) {
          // best effort
        }
      }
    } catch (error) {
      hilog.error(0x4f44, 'ODWindow', 'setImmersive failed: %{public}s',
        JSON.stringify(error));
    }
  }

  private refreshTopInset(win: window.Window): void {
    if (this.systemBarsImmersive) {
      return;
    }
    try {
      const avoid = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const vp: number = px2vp(avoid.topRect.height);
      this.avoidTopVp = vp;
      this.topInsetVp = vp;
      hilog.info(0x4f44, 'ODWindow', 'avoid top px=%{public}d -> vp=%{public}d',
        avoid.topRect.height, vp);
    } catch (error) {
      hilog.error(0x4f44, 'ODWindow', 'getWindowAvoidArea failed: %{public}s',
        JSON.stringify(error));
    }
  }

  /** 监听避让区 / 窗口尺寸变化（转屏、状态栏显隐后保持内边距正确）。 */
  private hookWindow(win: window.Window): void {
    if (this.winHooked) {
      return;
    }
    this.winHooked = true;
    try {
      win.on('avoidAreaChange', (data: window.AvoidAreaOptions) => {
        if (data.type !== window.AvoidAreaType.TYPE_SYSTEM || this.systemBarsImmersive) {
          return;
        }
        const vp: number = px2vp(data.area.topRect.height);
        this.avoidTopVp = vp;
        this.topInsetVp = vp;
      });
      win.on('windowSizeChange', (_size: window.Size) => {
        if (this.systemBarsImmersive) {
          return;
        }
        this.refreshTopInset(win);
      });
    } catch (error) {
      hilog.error(0x4f44, 'ODWindow', 'hookWindow failed: %{public}s',
        JSON.stringify(error));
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
      this.probeNote = t($r('app.string.log_surface_not_ready'));
      return false;
    }
    const panel = display.getDefaultDisplaySync();
    const w: number = this.sessionState.streamWidth > 0
      ? this.sessionState.streamWidth : panel.width;
    const h: number = this.sessionState.streamHeight > 0
      ? this.sessionState.streamHeight : panel.height;
    const rc: number = this.decoder.init(this.surfaceId, w, h);
    if (rc !== 0) {
      this.probeNote = t($r('app.string.log_decoder_init_failed'), rc);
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
    this.probeNote = t($r('app.string.log_stream_resize'), this.decoderW, this.decoderH, w, h);
    EventLog.append('decoder', t($r('app.string.log_stream_resize_event'), this.decoderW, this.decoderH, w, h));
  }

  private refreshStats(): void {
    this.stats = this.decoder.getStats();
    this.sessionState = this.session.snapshot();
    if (this.sessionState.connected !== this.lastConnectedForLog) {
      this.lastConnectedForLog = this.sessionState.connected;
      EventLog.append('connect', this.sessionState.connected
        ? t($r('app.string.log_connected_to'), this.sessionState.peer) : t($r('app.string.log_disconnected')));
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
    EventLog.append('stream', t($r('app.string.log_start_display'),
      this.sessionState.streamWidth, this.sessionState.streamHeight,
      this.sessionState.streamFps, this.sessionState.peer));
    this.streaming = true;
    this.paused = false;
    this.hudDim = false;
    this.syncChrome();
    if (this.hudTimer >= 0) clearTimeout(this.hudTimer);
    // The info pill fades after a few seconds; the exit control stays.
    this.hudTimer = setTimeout(() => {
      this.hudTimer = -1;
      this.hudDim = true;
    }, 4000);
  }

  private leaveStreaming(): void {
    if (!this.streaming) return;
    EventLog.append('stream', t($r('app.string.log_stream_ended')));
    this.streaming = false;
    this.cursorTrack.visible = false;
    if (this.hudTimer >= 0) {
      clearTimeout(this.hudTimer);
      this.hudTimer = -1;
    }
    this.syncChrome();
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
      this.cursorNote = t($r('app.string.log_sprite_decode_failed'), err.code);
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
    // 首启闸门：未同意前既不广播也不连网。这里 return 而不是延后 guard，
    // 是因为 autoStart 只由 surfaceReady 触发一次，闸门之后再调一次即可。
    if (!this.privacyAccepted) return;
    // surface 未就绪时不置 autoStarted。新增的"同意"路径会主动调 autoStart，
    // 而它可能早于 VideoLayer 的 surfaceReady；如果这时就置位，之后真正的
    // surfaceReady 回调会被 autoStarted 直接挡回，广播与监听永远不会启动。
    // 让 onSurfaceReady 那条路径来接这一棒。
    if (this.surfaceId.length === 0) return;
    this.autoStarted = true;
    const context = getContext(this) as common.UIAbilityContext;
    this.mdns.onState = (state: MdnsProbeState) => {
      this.mdnsState = state;
    };
    this.mdnsState = await this.mdns.register(context, this.settings.deviceName);
    // Discovery has to follow the interfaces, not the launch: starting with
    // Wi-Fi off used to leave the service unpublished until the next restart.
    this.mdns.startNetworkWatch(context);
    EventLog.append('mdns', this.mdnsState.registered
      ? t($r('app.string.log_mdns_ok'), this.mdnsState.serviceName)
      : t($r('app.string.log_mdns_fail'), this.mdnsState.serviceName, this.mdnsState.message));
    await this.startSession();
    this.probeNote = t($r('app.string.log_autostart_mdns'), this.mdnsState.registered ? 'OK' : 'FAIL');
  }

  private async startSession(): Promise<void> {
    if (this.surfaceId.length === 0) {
      this.probeNote = t($r('app.string.log_surface_not_ready'));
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
            ? t($r('app.string.log_first_frame'), this.decoderW, this.decoderH)
            : t($r('app.string.log_decoder_start_failed'), started);
          return;
        }
        this.decoder.pushFrame(frame);
      },
      (sprite: CursorSprite) => { this.decodeSprite(sprite); },
      (x: number, y: number, visible: boolean) => {
        this.onCursorPosition(x, y, visible);
      });
    this.probeNote = this.sessionState.lastMessage;
    EventLog.append('session', t($r('app.string.log_listening_9000'), this.sessionState.lastMessage));
    if (this.statsTimer < 0) {
      // 250ms rebuilt the whole page four times a second (both @State
      // sessionState and @State stats are assigned in refreshStats), which
      // competes with 120Hz cursor UDP callbacks for the JS thread. Halving
      // that churn keeps the overlay readable and the pointer smoother.
      this.statsTimer = setInterval(() => this.refreshStats(), 500);
    }
  }

  private async stopSession(): Promise<void> {
    EventLog.append('session', t($r('app.string.log_stop_listening')));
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
      serviceName: this.mdnsState.serviceName, message: t($r('app.string.paused_broadcast'))
    };
    this.cursorTrack.visible = false;
    this.probeNote = t($r('app.string.exited_display_hint'));
    EventLog.append('session', t($r('app.string.log_user_exited')));
  }

  private async resume(): Promise<void> {
    this.paused = false;
    const context = getContext(this) as common.UIAbilityContext;
    this.mdnsState = await this.mdns.register(context, this.settings.deviceName);
    await this.startSession();
    this.probeNote = t($r('app.string.resumed_broadcast'));
    EventLog.append('session', t($r('app.string.log_resume_broadcast')));
  }

  // ---------- debug console (POC 探针) ----------

  private debugProbeHevc(): void {
    this.hevcSupported = this.decoder.probeHevcSupport();
    this.debugNote = t($r('app.string.debug_hevc_state'),
      this.hevcSupported ? t($r('app.string.present')) : t($r('app.string.absent')));
  }

  private async debugRegister(): Promise<void> {
    const context = getContext(this) as common.UIAbilityContext;
    this.mdnsState = await this.mdns.register(context, this.settings.deviceName);
    this.debugNote = t($r('app.string.log_mdns_register'), this.mdnsState.message);
  }

  private async debugUnregister(): Promise<void> {
    const note: string = await this.mdns.unregister();
    this.mdnsState = {
      registered: false,
      serviceType: this.mdnsState.serviceType,
      serviceName: this.mdnsState.serviceName,
      message: note
    };
    this.debugNote = t($r('app.string.log_mdns_unregister'), note);
  }

  /** Parse the bundled Annex B sample into access units (no decode). */
  private debugLoadStream(): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const bytes: Uint8Array = context.resourceManager.getRawFileContentSync(STREAM_FILE);
      this.streamAus = this.decoder.loadStream(bytes);
      this.debugNote = t($r('app.string.log_stream_parsed'), bytes.length, this.streamAus);
    } catch (error) {
      const err = error as Error;
      this.debugNote = t($r('app.string.log_load_stream_failed'), err.message);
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
      this.debugNote = t($r('app.string.log_surface_not_ready_short'));
      return;
    }
    await this.stopSession();
    const rc: number = this.decoder.init(this.surfaceId, STREAM_WIDTH, STREAM_HEIGHT);
    if (rc !== 0) {
      this.debugNote = t($r('app.string.log_init_failed'), rc);
      return;
    }
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const bytes: Uint8Array = context.resourceManager.getRawFileContentSync(STREAM_FILE);
      this.streamAus = this.decoder.loadStream(bytes);
    } catch (error) {
      const err = error as Error;
      this.debugNote = t($r('app.string.log_load_stream_failed'), err.message);
      this.decoder.reset();
      return;
    }
    const started: number = this.decoder.start();
    if (started !== 0) {
      this.debugNote = t($r('app.string.log_start_failed'), started);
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
    this.debugNote = t($r('app.string.log_replaying_aus'), this.streamAus);
    this.startStatsTimer();
  }

  private async stopReplay(): Promise<void> {
    if (!this.replaying) return;
    this.replaying = false;
    this.decoder.stop();
    this.decoder.reset();
    this.stopStatsTimer();
    this.stats = this.decoder.getStats();
    this.debugNote = t($r('app.string.log_replay_stopped'));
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
    this.debugNote = t($r('app.string.log_session_restarted'));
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
      this.debugNote = t($r('app.string.log_no_frame_keyframe'));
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
        ? t($r('app.string.log_device_name_set'), name)
        : t($r('app.string.log_device_name_reset')))
      : t($r('app.string.log_device_name_save_failed'), this.mdnsState.message);
    EventLog.append('settings', t($r('app.string.log_device_name_changed'),
      name.length > 0 ? name : t($r('app.string.default_name')),
      this.mdnsState.registered ? t($r('app.string.success')) : t($r('app.string.failure'))));
  }

  private setAnalytics(on: boolean): void {
    this.showAnalytics = on;
    this.settings.showAnalytics = on;
    const context = getContext(this) as common.UIAbilityContext;
    AppPrefs.save(context, this.settings);
    EventLog.append('settings', t($r('app.string.log_perf_overlay'),
      on ? t($r('app.string.state_on')) : t($r('app.string.state_off'))));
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

  /**
   * 读取「开发者模式」是否已开启（USB 说明页单按钮的路由依据）。
   *
   * 系统没有开放给第三方应用查询/开启开发者模式的 API，但系统设置数据库
   * （DEVICE_SHARED 域）里的状态项普通应用可无权限读取（华为 FAQ 做法）：
   * - HDC_STATUS：USB 调试（HDC）开关，'true' / 'false'；
   * - DEVELOPMENT_SETTINGS_STATUS：开发者选项开关，'true' / 'false'。
   * 真机（HarmonyOS API 26）实测：开发者模式已开启时 HDC_STATUS='true'，
   * 而 DEVELOPMENT_SETTINGS_STATUS 读不到（返回 defValue 'NONE'）。
   * 因此只要任一键有确定值（'true'/'false'）就说明开发者模式已开启；
   * 两个都读不到，或读取抛错，按「未开启」处理，送去「关于本机」。
   */
  private readDevOptionsOn(): boolean {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const dev: string = settings.getValueSync(context, 'DEVELOPMENT_SETTINGS_STATUS',
        'NONE', settings.domainName.DEVICE_SHARED);
      const hdc: string = settings.getValueSync(context, 'HDC_STATUS',
        'NONE', settings.domainName.DEVICE_SHARED);
      hilog.info(0x4f44, 'ODUsb', 'settings dev=%{public}s hdc=%{public}s', dev, hdc);
      return dev === 'true' || hdc === 'true' || hdc === 'false';
    } catch (error) {
      hilog.error(0x4f44, 'ODUsb', 'read settings failed: %{public}s',
        JSON.stringify(error));
      return false;
    }
  }

  private refreshDevOptions(): void {
    this.devOptionsOn = this.readDevOptionsOn();
  }

  /**
   * USB 说明页唯一按钮的跳转逻辑。
   *
   * - 开发者模式未开启：系统里还没有「开发者选项」页，直接进关于本机，
   *   让用户按步骤连点「软件版本」7 次开启（需输密码并重启设备）；
   * - 开发者模式已开启：直接进「开发者选项」页，USB 调试开关就在同页，
   *   用户打开后返回即可自动连接，无需重启本应用。
   */
  private openUsbSetup(): void {
    const devOn: boolean = this.readDevOptionsOn();
    this.devOptionsOn = devOn;
    if (devOn) {
      EventLog.append('nav', t($r('app.string.help_usb_open_dev')));
      this.openSettingPage('developer_options_settings');
    } else {
      EventLog.append('nav', t($r('app.string.help_usb_open_about')));
      this.openSettingPage('about_device');
    }
  }

  /**
   * 拉起系统设置指定子页。子页不存在或 uri 不支持时：开发者选项页退回
   * 「关于本机」（最常见原因就是开发者模式尚未开启，系统里没有该页），
   * 其它情况退回设置首页。
   */
  private openSettingPage(uri: string): void {
    try {
      const context = getContext(this) as common.UIAbilityContext;
      const want: Want = {
        bundleName: 'com.huawei.hmos.settings',
        abilityName: 'com.huawei.hmos.settings.MainAbility',
        uri: uri
      };
      context.startAbility(want).catch(() => {
        const fallback: Want = {
          bundleName: 'com.huawei.hmos.settings',
          abilityName: 'com.huawei.hmos.settings.MainAbility'
        };
        if (uri === 'developer_options_settings') {
          fallback.uri = 'about_device';
        }
        context.startAbility(fallback).catch(() => {
          // 系统设置完全不可用：说明页上仍保留手动路径
        });
      });
    } catch (error) {
      // 不阻塞页面，用户可手动按步骤进入
    }
  }

  /**
   * 联系方式一行点击即复制：邮箱和微信号都太长，让用户手抄不现实，
   * 也不假设系统里一定装了邮件客户端，所以统一走剪贴板 + toast。
   */
  private async copyValue(value: string): Promise<void> {
    try {
      const data: pasteboard.PasteData = pasteboard.createData(
        pasteboard.MIMETYPE_TEXT_PLAIN, value);
      await pasteboard.getSystemPasteboard().setData(data);
      promptAction.showToast({ message: t($r('app.string.copied')), duration: 1500 });
    } catch (error) {
      promptAction.showToast({ message: t($r('app.string.copy_failed')), duration: 1500 });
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
      Text(this.replaying ? t($r('app.string.local_replay'))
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
      Text(t($r('app.string.hud_frame_age'), this.frameAgeMs(), this.sessionState.capAgeAvgMs.toFixed(0)))
        .fontSize(10)
        .fontColor('#FFD479')
        .margin({ top: 2 })
      Text(`enc/net ${this.sessionState.encodeMs.toFixed(0)}/${this.sessionState.netMs.toFixed(0)} ms` +
        `   feed ${this.stats.avgFeedLagMs.toFixed(1)}  render ${this.stats.avgRenderMs.toFixed(1)}`)
        .fontSize(10)
        .fontColor('#D8D8E2')
        .margin({ top: 2 })
      Text(t($r('app.string.hud_codec_callback'), this.stats.avgCallbackMs.toFixed(1), this.stats.maxCallbackMs.toFixed(0)) +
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
      Button(t($r('app.string.done')))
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
      this.PanelHeader(t($r('app.string.settings')), false, true)

      Scroll(this.titleScroller) {
        Column() {
          // NavDestination has no titleMode(Free). Emulate the collapsing
          // large title: the block shrinks to zero and fades as the user
          // scrolls past the hysteresis threshold; PanelHeader fades its own
          // title in at the same moment. Height/opacity animate, no layout
          // thrash on every scroll frame.
          Column() {
            Text(t($r('app.string.settings')))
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
            versionText: this.appVersion,
            streamText: this.sessionState.streamWidth > 0
              ? `${this.sessionState.streamWidth}×${this.sessionState.streamHeight}`
              : '—'
          })

          // ---- 设备 ----
          SettingsGroup({
            title: t($r('app.string.device')),
            footer: t($r('app.string.device_footer'))
          }) {
            DeviceNameField({
              name: this.deviceNameDraft,
              onSave: (raw: string) => {
                this.deviceNameDraft = raw;
                this.applyDeviceName();
              }
            })
            SettingItem({
              icon: 'perf', tone: 'teal', title: t($r('app.string.perf_overlay')),
              subtitle: t($r('app.string.perf_overlay_sub')),
              trailing: 'toggle', toggleOn: this.showAnalytics,
              showDivider: false,
              onToggle: (on: boolean) => { this.setAnalytics(on); }
            })
          }

          // ---- 诊断 ----
          SettingsGroup({
            title: t($r('app.string.diagnostics')),
            footer: t($r('app.string.diagnostics_footer'))
          }) {
            SettingItem({
              icon: 'log', tone: 'violet', title: t($r('app.string.connection_log')),
              subtitle: t($r('app.string.connection_log_sub')),
              onTap: () => { this.openLog(); }
            })
            SettingItem({
              icon: 'metrics', tone: 'orange', title: t($r('app.string.detailed_metrics')),
              subtitle: t($r('app.string.detailed_metrics_sub')),
              showDivider: false,
              onTap: () => { this.openMetrics(); }
            })
          }

          // ---- 连接与帮助 ----
          SettingsGroup({
            title: t($r('app.string.connect_and_help')),
            footer: t($r('app.string.connect_footer'))
          }) {
            SettingItem({
              icon: 'usb', tone: 'blue', title: t($r('app.string.usb_connection')),
              subtitle: t($r('app.string.usb_sub')),
              trailing: 'none',
              onTap: () => { this.openUsbHelp(); }
            })
            SettingItem({
              icon: 'wifi', tone: 'teal', title: t($r('app.string.wifi_connection')),
              subtitle: t($r('app.string.wifi_sub')),
              trailing: 'none',
              onTap: () => {
                this.showHelp(t($r('app.string.wifi_connection')),
                  t($r('app.string.help_wifi_body')));
              }
            })
            SettingItem({
              icon: 'rotate', tone: 'orange', title: t($r('app.string.rotate_touch')),
              subtitle: t($r('app.string.rotate_sub')),
              trailing: 'none',
              onTap: () => {
                this.showHelp(t($r('app.string.rotate_touch')),
                  t($r('app.string.help_rotate_body')));
              }
            })
            SettingItem({
              icon: 'monitor', tone: 'violet', title: t($r('app.string.get_desktop_app')),
              // 官网尚未适配本分支，先指向本项目的落地页；上游合并后再换回 opendisplay.app
              subtitle: 'mengyuefeitian.github.io/opendisplay-harmony',
              showDivider: false,
              onTap: () => { this.openUrl('https://mengyuefeitian.github.io/opendisplay-harmony'); }
            })
          }

          // ---- 关于 ----
          // Two levels on purpose: this fork's own links are first-class rows;
          // the upstream project is a parent row with its two links indented and
          // toned down, so the upstream work is credited without dominating the
          // page that ships this build.
          SettingsGroup({
            title: t($r('app.string.about')),
            footer: t($r('app.string.about_footer'))
          }) {
            InfoRow({ label: t($r('app.string.version')), value: this.versionLabel(), rowHeight: 44 })
            // 联系方式与法务文本：邮箱/微信号点击复制（值太长不适合手抄），
            // 两份文本托管在本项目 GitHub Pages，官网适配后再考虑迁移。
            SettingItem({
              title: t($r('app.string.about_email')), subtitle: 'mengyuefeitian@live.cn',
              rowHeight: 48, trailing: 'none',
              onTap: () => { this.copyValue('mengyuefeitian@live.cn'); }
            })
            SettingItem({
              title: t($r('app.string.about_wechat')), subtitle: 'xiaoanhome925',
              rowHeight: 48, trailing: 'none',
              onTap: () => { this.copyValue('xiaoanhome925'); }
            })
            // 两份文本在应用内阅读（rawfile/legal/*.md）。不再跳 GitHub Pages：
            // 审核要求政策入口在应用内可打开，外链一旦 404 或断网就是一次驳回。
            SettingItem({
              title: t($r('app.string.privacy_policy')),
              rowHeight: 48,
              onTap: () => { this.openDoc(DEST_DOC_PRIVACY); }
            })
            SettingItem({
              title: t($r('app.string.terms_of_service')),
              rowHeight: 48,
              onTap: () => { this.openDoc(DEST_DOC_TERMS); }
            })
            SettingItem({
              title: t($r('app.string.github_repo')), subtitle: 'mengyuefeitian/opendisplay-harmony',
              rowHeight: 48,
              onTap: () => { this.openUrl('https://github.com/mengyuefeitian/opendisplay-harmony'); }
            })
            InfoRow({ label: t($r('app.string.upstream_project')), value: 'peetzweg / opendisplay',
              rowHeight: 44 })
            SettingItem({
              title: 'opendisplay.app', subtitle: 'peetzweg/opendisplay',
              rowHeight: 48, indent: 24, subtle: true,
              onTap: () => { this.openUrl('https://opendisplay.app'); }
            })
            SettingItem({
              title: t($r('app.string.github_repo')), subtitle: 'peetzweg/opendisplay',
              rowHeight: 48, indent: 24, subtle: true, showDivider: false,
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

  /**
   * 法务文本页（设置 → 隐私政策 / 用户协议）。
   * 正文来自 rawfile/legal/*.md，纯本地渲染：不联网、不依赖 GitHub Pages
   * 部署状态，断网也读得到，审核员在飞行模式下复测同样成立。
   */
  @Builder
  DocPanel(title: string, doc: string) {
    Column() {
      this.PanelHeader(title, true)
      MarkdownView({ doc: doc })
        .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.od_page'))
  }

  /**
   * USB 连接说明页。
   *
   * USB 模式在 Mac 端走 hdc 转发，手机上必须开启「开发者模式」并打开
   * 「USB 调试」——这是用户自己必须做的前置操作，所以说明与入口都放在这里，
   * 而不是一句"插上线自动连接"把门槛藏起来。底部只有一个按钮，按系统里的
   * 开发者模式状态自动路由：未开启 → 关于本机；已开启 → 开发者选项。
   */
  @Builder
  UsbHelpPanel() {
    Column() {
      this.PanelHeader(t($r('app.string.usb_connection')), true)
      Scroll() {
        Column() {
          Text(t($r('app.string.help_usb_body')))
            .fontSize(15)
            .lineHeight(23)
            .fontColor($r('app.color.od_text_1'))
            .width('100%')
            .padding({ left: 4, right: 4 })

          Text(t($r('app.string.help_usb_steps_title')))
            .fontSize(12.5)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.od_text_2'))
            .width('100%')
            .margin({ top: 22, bottom: 8 })
            .padding({ left: 4 })

          Column() {
            this.UsbStep(1, t($r('app.string.help_usb_step1')))
            this.UsbStep(2, t($r('app.string.help_usb_step2')))
            this.UsbStep(3, t($r('app.string.help_usb_step3')))
          }
          .width('100%')
          .padding({ left: 14, right: 14, top: 4, bottom: 4 })
          .backgroundColor($r('app.color.od_card'))
          .borderRadius(16)

          // 只保留一个按钮：按系统里的开发者模式状态决定去「关于本机」
          // 还是直达「开发者选项」，按钮文案同步说明将要去的地方。
          Button(t(this.devOptionsOn ? $r('app.string.help_usb_open_dev') : $r('app.string.help_usb_open_about')))
            .fontSize(16)
            .fontWeight(FontWeight.Medium)
            .fontColor('#FFFFFF')
            .backgroundColor($r('app.color.od_accent'))
            .width('100%')
            .height(46)
            .margin({ top: 20 })
            .onClick(() => { this.openUsbSetup(); })

          Text(t($r('app.string.help_usb_dev_hint')))
            .fontSize(12)
            .lineHeight(18)
            .fontColor($r('app.color.od_text_3'))
            .width('100%')
            .margin({ top: 10 })
            .padding({ left: 4, right: 4 })

          Text(t($r('app.string.help_usb_no_restart')))
            .fontSize(12)
            .lineHeight(18)
            .fontColor($r('app.color.od_text_3'))
            .width('100%')
            .margin({ top: 6 })
            .padding({ left: 4, right: 4 })
        }
        .width('100%')
        .padding({ left: 16, right: 16, top: 8, bottom: 24 })
        .alignItems(HorizontalAlign.Start)
      }
      .layoutWeight(1)
      .scrollBar(BarState.Off)
      .align(Alignment.Top)
    }
    .width('100%')
    .height('100%')
    .backgroundColor($r('app.color.od_page'))
  }

  /** 说明页里的一条编号步骤：圆形序号 + 自动换行的正文。 */
  @Builder
  UsbStep(index: number, text: string) {
    Row() {
      Row() {
        Text(`${index}`)
          .fontSize(12)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('app.color.od_accent'))
      }
      .width(22)
      .height(22)
      .borderRadius(11)
      .backgroundColor($r('app.color.od_accent_soft'))
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .margin({ right: 10, top: 1 })

      Text(text)
        .fontSize(14)
        .lineHeight(20)
        .fontColor($r('app.color.od_text_1'))
        .layoutWeight(1)
    }
    .width('100%')
    .alignItems(VerticalAlign.Top)
    .padding({ top: 10, bottom: 10 })
  }

  /**
   * 首启隐私闸门。
   *
   * 合规依据（AppGallery 审核）：首次启动必须显性提示阅读并同意隐私政策与
   * 用户协议，用户点"同意"后才允许进入主界面；未同意前不得初始化任何数据
   * 相关能力（本应用对应 mDNS 广播与 TCP 监听，两者都在 autoStart 里）。
   *
   * 因此这层做得比"一张遮罩"更硬：
   *   1. 未同意时 autoStart 直接 return，广播与监听都不会发生；
   *   2. 两份文本在弹窗内部阅读，不跳浏览器、不 push destination；
   *   3. 没有"关闭"按钮，只有"同意"与"不同意"；不同意即退出应用。
   */
  @Builder
  PrivacyGate() {
    Column() {
      if (this.gateDoc.length > 0) {
        // ---- 阅读态：铺满全屏，顶部返回，底部保留同意入口 ----
        Row() {
          Button() {
            Text('‹').fontSize(28).fontColor($r('app.color.od_accent'))
          }
          .type(ButtonType.Normal)
          .backgroundColor(Color.Transparent)
          .width(40)
          .height(40)
          .margin({ left: -8 })
          .onClick(() => { this.gateDoc = ''; })

          Text(this.gateDoc === 'privacy'
            ? t($r('app.string.privacy_policy'))
            : t($r('app.string.terms_of_service')))
            .fontSize(17)
            .fontWeight(FontWeight.Medium)
            .fontColor($r('app.color.od_text_1'))
            .margin({ left: 4 })
          Blank()
        }
        .width('100%')
        .height(44)
        .padding({ left: 20, right: 20 })

        MarkdownView({ doc: this.gateDoc })
          .layoutWeight(1)

        Column() {
          this.GatePrimaryButton()
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 10, bottom: 24 })
      } else {
        // ---- 同意态：居中卡片压在暗色遮罩上 ----
        Blank()

        Column() {
          Text(t($r('app.string.privacy_gate_title')))
            .fontSize(20)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.od_text_1'))
            .width('100%')

          Text(t($r('app.string.privacy_gate_body')))
            .fontSize(14)
            .lineHeight(22)
            .fontColor($r('app.color.od_text_2'))
            .width('100%')
            .margin({ top: 12 })

          Row() {
            Button() {
              Text(t($r('app.string.privacy_policy')))
                .fontSize(14)
                .fontColor($r('app.color.od_accent'))
                .decoration({ type: TextDecorationType.Underline, color: $r('app.color.od_accent') })
            }
            .type(ButtonType.Normal)
            .backgroundColor(Color.Transparent)
            .padding(0)
            .onClick(() => { this.gateDoc = 'privacy'; })

            Text('·')
              .fontSize(14)
              .fontColor($r('app.color.od_text_3'))
              .margin({ left: 10, right: 10 })

            Button() {
              Text(t($r('app.string.terms_of_service')))
                .fontSize(14)
                .fontColor($r('app.color.od_accent'))
                .decoration({ type: TextDecorationType.Underline, color: $r('app.color.od_accent') })
            }
            .type(ButtonType.Normal)
            .backgroundColor(Color.Transparent)
            .padding(0)
            .onClick(() => { this.gateDoc = 'terms'; })
          }
          .width('100%')
          .margin({ top: 14 })

          this.GatePrimaryButton()

          Button(t($r('app.string.privacy_gate_decline')))
            .fontSize(14)
            .fontColor($r('app.color.od_text_3'))
            .backgroundColor(Color.Transparent)
            .width('100%')
            .height(38)
            .margin({ top: 2 })
            .onClick(() => { this.declinePrivacy(); })
        }
        .width('86%')
        .backgroundColor($r('app.color.od_card'))
        .borderRadius(20)
        .padding({ left: 22, right: 22, top: 24, bottom: 12 })

        Blank()
      }
    }
    .width('100%')
    .height('100%')
    // 遮罩不透出背后的首页：同意之前用户看到的只应该是这份协议。
    .backgroundColor(this.gateDoc.length > 0
      ? $r('app.color.od_page')
      : '#E6000000')
    // 闸门出现在冷启第一帧，此时 topInsetVp 可能还是 0（沉浸式设置尚未回
    // 调），给一个最小内边距，避免阅读态标题被状态栏压住。
    .padding({ top: Math.max(this.topInsetVp, 24) })
  }

  /** 弹窗与阅读态共用的主按钮，避免两处文案和样式各写一遍。 */
  @Builder
  GatePrimaryButton() {
    Button(t($r('app.string.privacy_gate_agree')))
      .fontSize(16)
      .fontWeight(FontWeight.Medium)
      .fontColor('#FFFFFF')
      .backgroundColor(ACCENT)
      .width('100%')
      .height(46)
      .margin({ top: 18 })
      .onClick(() => { this.acceptPrivacy(); })
  }

  /** Connection log, styled after the design mockup's 连接日志 page. */
  @Builder
  LogPanel() {
    Column() {
      this.PanelHeader(t($r('app.string.connection_log')), true)

      Scroll() {
        Column() {
          Text(t($r('app.string.connection_log')))
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.od_text_1'))
            .width('100%')
            .margin({ top: 8, bottom: 16 })
            .padding({ left: 4 })

          Row() {
            Button(t($r('app.string.copy')))
              .fontSize(13)
              .height(36)
              .backgroundColor($r('app.color.od_card'))
              .fontColor($r('app.color.od_accent'))
              .borderRadius(10)
              .onClick(() => { this.copyLog(); })
            Button(t($r('app.string.clear')))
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
              Text(this.logText.length > 0 ? this.logText : t($r('app.string.no_logs_yet')))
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

          Text(t($r('app.string.logs_in_memory')))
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
      this.PanelHeader(t($r('app.string.detailed_metrics')), true)

      Scroll() {
        Column() {
          Text(t($r('app.string.detailed_metrics')))
            .fontSize(30)
            .fontWeight(FontWeight.Bold)
            .fontColor($r('app.color.od_text_1'))
            .width('100%')
            .margin({ top: 8, bottom: 16 })
            .padding({ left: 4 })

          // All read-only rows sit on one white card (design mockup .gcard).
          Column() {
          // ---- 诊断：原有只读指标全部保留 ----
          this.DiagSection(t($r('app.string.service_discovery')))
          InfoRow({ label: t($r('app.string.type')), value: this.mdnsState.serviceType })
          InfoRow({ label: t($r('app.string.name')), value: this.mdnsState.serviceName })
          InfoRow({ label: t($r('app.string.status')), value: this.mdnsState.registered ? t($r('app.string.broadcasting')) : t($r('app.string.not_broadcasting')) })
          InfoRow({ label: t($r('app.string.device_id')), value: this.sessionState.helloSent ? t($r('app.string.reported')) : t($r('app.string.not_reported')) })

          this.DiagSection(t($r('app.string.connection')))
          InfoRow({ label: t($r('app.string.listening')), value: this.sessionState.listening ? t($r('app.string.port_9000')) : t($r('app.string.not_listening')) })
          InfoRow({ label: t($r('app.string.peer')), value: this.sessionState.peer })
          InfoRow({ label: 'hello', value: `#${this.sessionState.helloCount}` })
          InfoRow({ label: 'welcome', value: this.sessionState.welcome })
          InfoRow({ label: t($r('app.string.display')), value: `${this.sessionState.streamCodec} ` +
            `${this.sessionState.streamWidth}×${this.sessionState.streamHeight}` +
            `@${this.sessionState.streamFps}` })
          InfoRow({ label: t($r('app.string.frames')), value: t($r('app.string.diag_frames'),
            this.sessionState.videoFrames, this.sessionState.controlFrames) })

          this.DiagSection(t($r('app.string.decoding')))
          InfoRow({ label: t($r('app.string.decoder')), value: this.stats.codecName })
          InfoRow({ label: t($r('app.string.status')), value: this.stats.state })
          InfoRow({ label: t($r('app.string.output')), value: `${this.stats.width}×${this.stats.height}` })
          InfoRow({ label: t($r('app.string.push_render')), value: `${this.stats.framesPushed} / ${this.stats.framesRendered}` })
          InfoRow({ label: t($r('app.string.errors')), value: `${this.stats.decodeErrors}` })
          InfoRow({ label: t($r('app.string.latency')), value: `${this.stats.avgMs.toFixed(1)} / ` +
            `${this.stats.p95Ms.toFixed(1)} / ${this.stats.maxMs.toFixed(1)} ms` })

          this.DiagSection(t($r('app.string.latency_breakdown')))
          InfoRow({ label: t($r('app.string.frame_age')), value: t($r('app.string.diag_frame_age_value'), this.frameAgeMs()) })
          InfoRow({ label: t($r('app.string.capture_to_arrival')), value: t($r('app.string.diag_cap_age'),
            this.sessionState.capAgeMs, this.sessionState.capAgeAvgMs.toFixed(0)) })
          InfoRow({ label: t($r('app.string.encode_network')), value: `${this.sessionState.encodeMs} / ` +
            `${this.sessionState.netMs} ms` })
          InfoRow({ label: t($r('app.string.feed_render')), value: `${this.stats.avgFeedLagMs.toFixed(1)} / ` +
            `${this.stats.avgRenderMs.toFixed(1)} ms` })
          InfoRow({ label: t($r('app.string.codec_callback')), value: `${this.stats.avgCallbackMs.toFixed(1)} ms` +
            t($r('app.string.diag_max_suffix'), this.stats.maxCallbackMs.toFixed(0)) })
          InfoRow({ label: t($r('app.string.stamp_frames')), value: `${this.sessionState.telemetryFrames} / ` +
            `${this.sessionState.videoFrames}` })

          this.DiagSection(t($r('app.string.geometry_accuracy')))
          InfoRow({ label: t($r('app.string.stream_display_box')), value: `${this.sessionState.streamWidth}×` +
            `${this.sessionState.streamHeight} / ${this.viewW.toFixed(0)}×${this.viewH.toFixed(0)}` })
          InfoRow({ label: t($r('app.string.ratio')), value: t($r('app.string.diag_ratio_value'), (this.sessionState.streamWidth /
            (this.sessionState.streamHeight > 0 ? this.sessionState.streamHeight : 1)).toFixed(3)) +
            ` / UI ${this.videoRatio().toFixed(3)}` })
          InfoRow({ label: t($r('app.string.sprite_hotspot')), value: `ax=${this.spriteAx.toFixed(2)} ` +
            `ay=${this.spriteAy.toFixed(2)} → ${this.cursorTrack.ox.toFixed(1)},` +
            `${this.cursorTrack.oy.toFixed(1)} vp` })

          this.DiagSection(t($r('app.string.cursor_input')))
          InfoRow({ label: 'UDP', value: this.sessionState.cursorPort > 0
            ? `:${this.sessionState.cursorPort} ${this.sessionState.cursorUdp}` : t($r('app.string.unbound')) })
          InfoRow({ label: t($r('app.string.position')), value: `v=${this.sessionState.cursorV} ` +
            `x=${this.sessionState.cursorX.toFixed(2)} y=${this.sessionState.cursorY.toFixed(2)}` })
          InfoRow({ label: 'sprite', value: t($r('app.string.received_n_index'), this.sessionState.spriteCount) })
          InfoRow({ label: t($r('app.string.sprite_size')), value: this.cursorNote })
          InfoRow({ label: t($r('app.string.touch_scroll')), value: `${this.sessionState.touchesSent} / ${this.sessionState.scrollsSent}` })
          InfoRow({ label: t($r('app.string.clock_offset')), value: `${this.sessionState.clockOffsetMs} ms` })

          this.DiagSection(t($r('app.string.actions')))
          Row() {
            Button(t($r('app.string.rebroadcast')))
              .layoutWeight(1)
              .height(38)
              .fontSize(13)
              .backgroundColor($r('app.color.od_card'))
              .fontColor($r('app.color.od_accent'))
              .borderRadius(10)
              .onClick(() => { this.resume(); this.pathStack.clear(true); })
            Button(t($r('app.string.restart_session')))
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
          this.DiagSection(t($r('app.string.debug')))
          // A Button, not a clickable Row: inside a Scroll a plain onClick is
          // rejected by the scrollable's gesture judge ("Click gesture judge
          // reject" in the log), so the entry silently did nothing.
          Button({ type: ButtonType.Normal, stateEffect: true }) {
            Row() {
              Text(t($r('app.string.debug_console')))
                .fontSize(16)
                .fontColor($r('app.color.od_text_1'))
                .layoutWeight(1)
              Text(t($r('app.string.debug_sub')))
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
      onResendHello: () => { this.session.resendHello(); this.debugNote = t($r('app.string.log_resent_hello')); },
      onKeyframe: () => { this.session.sendKeyframeRequest(); this.debugNote = t($r('app.string.log_requested_keyframe')); },
      onSendClosing: () => { this.session.sendClosing(); this.debugNote = t($r('app.string.log_sent_closing')); },
      onRestartSession: () => { this.restartSession(); }
    })
  }

  build() {
    Stack() {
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
      .backgroundColor(this.panelBackdrop ? $r('app.color.od_page') : '#000000')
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

      // 首启闸门压在最上层：未同意前首页不可交互，也就不会被当成"已进入"。
      if (this.privacyGateReady && !this.privacyAccepted) {
        this.PrivacyGate()
      }
    }
    .width('100%')
    .height('100%')
  }
}
