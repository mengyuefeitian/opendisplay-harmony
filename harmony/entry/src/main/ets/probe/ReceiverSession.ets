import socket from '@ohos.net.socket';
import { BusinessError } from '@kit.BasicServicesKit';
import { display } from '@kit.ArkUI';
import util from '@ohos.util';
import { hilog } from '@kit.PerformanceAnalysisKit';
import {
  stripFrame, computeLag, smooth, StrippedFrame, LagBreakdown
} from '../protocol/FrameTelemetry';

export interface ReceiverState {
  listening: boolean;
  connected: boolean;
  peer: string;
  helloSent: boolean;
  helloCount: number;
  welcome: string;
  streamCodec: string;
  streamWidth: number;
  streamHeight: number;
  streamFps: number;
  framesReceived: number;
  videoFrames: number;
  controlFrames: number;
  cursorPort: number;
  cursorUdp: string;
  cursorAcked: boolean;
  cursorSeq: number;
  cursorX: number;
  cursorY: number;
  cursorV: number;
  cursorDropped: number;
  /** Total cursor samples since the session started, plus a 1s window rate
   *  and the worst inter-sample gap in that window. 120 Hz means a healthy
   *  stream shows ~120/s with gaps near 8ms; a low rate points at the link,
   *  a high rate with visible stepping points at the renderer. */
  cursorMsgs: number;
  cursorRate: number;
  cursorGapMs: number;
  spriteCount: number;
  spriteNote: string;
  touchesSent: number;
  scrollsSent: number;
  clockOffsetMs: number;
  /** PROTOCOL.md 5.1 telemetry: capture->arrival split, before local decode.
   * capAge = encode + net. Only present when the sender stamped the frame;
   * a 0 clockOffset (before the first pong) makes these relative, not absolute. */
  capAgeMs: number;
  capAgeAvgMs: number;
  netMs: number;
  encodeMs: number;
  telemetryFrames: number;
  /** Sender-clock capture time of the most recent stamped frame. UI derives
   * "how old is the picture I am looking at" from Date.now() - (this + offset). */
  lastCapMs: number;
  /** PROTOCOL.md 6.2 / 8.2: sender health piggybacked on its `ping`. These
   *  feed the performance overlay (P4 showAnalytics). Optional so the state
   *  literal in Index.ets needs no change. */
  drops?: number;
  encDrops?: number;
  netDrops?: number;
  pending?: number;
  inp50?: number;
  inp95?: number;
  capFps?: number;
  lastMessage: string;
}

export type VideoFrameHandler = (frame: Uint8Array) => void;

/** PROTOCOL.md 6.2: nw/nh are sprite size normalized to the display, ax/ay the hotspot within the sprite. */
export interface CursorSprite {
  nw: number;
  nh: number;
  ax: number;
  ay: number;
  png: Uint8Array;
}

export type CursorSpriteHandler = (sprite: CursorSprite) => void;

/** Position updates ride UDP at input rate; @500ms telemetry polling is far too slow for the pointer. */
export type CursorHandler = (x: number, y: number, visible: boolean) => void;

interface VideoCapsEntry {
  codec: string;
  maxWidth: number;
  maxHeight: number;
  maxFrameRate: number;
}

interface PanelFacts {
  pixelsWide: number;
  pixelsHigh: number;
  scale: number;
  // The desktop the receiver itself runs. A phone has none, so both stay
  // absent (6.7 requires "both or neither").
  pointsWide?: number;
  pointsHigh?: number;
}

interface HelloMessage {
  type: string;
  pixelsWide: number;
  pixelsHigh: number;
  scale: number;
  device: string;
  id: string;
  pv: number;
  displayMaxFrameRate: number;
  videoCaps: VideoCapsEntry[];
  panel: PanelFacts;
  cursorPort: number;
}

interface PingMessage {
  type: string;
  t: number;
}

interface TouchMessage {
  type: string;
  phase: string;
  x: number;
  y: number;
  t?: number;
}

interface ScrollMessage {
  type: string;
  dx: number;
  dy: number;
}

/**
 * PROTOCOL.md 6.3: `cursorAck` is NOT a private extension. It is the
 * delivery confirmation for the first accepted datagram of a UDP flow
 * ("a control message with no other fields"), also used by upstream
 * Shared/StreamReceiver.swift:584 and Android ReceiverServer.kt:369.
 * README 16.3 originally called it invented; that was an audit error.
 */
interface CursorAckMessage {
  type: string;
}

interface SimpleMessage {
  type: string;
}

/** PROTOCOL.md 6.1: `stats` is free-form telemetry for the sender's log. */
interface StatsMessage {
  type: string;
  decodeAvgMs: number;
  decodeP95Ms: number;
  decodeErrors: number;
  framesRendered: number;
  cursorRate: number;
  note: string;
}

/** PROTOCOL.md 6.1, pv 3: stylus input. */
export interface PencilSample {
  phase: string;   // down | move | up | hover
  x: number;
  y: number;
  pressure: number;
  azimuth: number;
  altitude: number;
  rotation: number;
}

interface PencilMessage extends PencilSample {
  type: string;
  t?: number;
}

/** PROTOCOL.md 6.1, pv 3: stylus hover enter/leave. */
interface ProximityMessage {
  type: string;
  entering: boolean;
  x: number;
  y: number;
}

interface KeyframeMessage {
  type: string;
}

// PROTOCOL.md 6.1: receiver -> sender, "user quit the app, stop redialing".
interface ClosingMessage {
  type: string;
}

// PROTOCOL.md 6.2 / 6.3: sender -> receiver cursor, over TCP or UDP 9001.
interface CursorMessage {
  type?: string;
  x?: number;
  y?: number;
  v?: number;
  s?: number;
}

interface ControlMessage {
  type?: string;
  pv?: number;
  min?: number;
  codec?: string;
  width?: number;
  height?: number;
  framesPerSecond?: number;
  t?: number;
  mt?: number;
  message?: string;
  png?: string;
  nw?: number;
  nh?: number;
  ax?: number;
  ay?: number;
  // PROTOCOL.md 6.2: sender->receiver `ping` health counters (8.2).
  drops?: number;
  encDrops?: number;
  netDrops?: number;
  pending?: number;
  inp50?: number;
  inp95?: number;
  capFps?: number;
  // PROTOCOL.md 6.6: `power` action.
  action?: string;
}

const MAX_FRAME_BYTES: number = 64 * 1024 * 1024;
const JSON_LIMIT: number = 32768;
const PING_INTERVAL_MS: number = 2000;
const LIVENESS_TIMEOUT_MS: number = 5000;
const CURSOR_PORT: number = 9001;
const ROTATION_DEBOUNCE_MS: number = 200;

/**
 * Stage-2 receiver: TCP 9000 session + UDP 9001 cursor side channel,
 * touch/scroll back-channel, NTP-style clock offset, and re-hello on
 * panel changes. All message shapes follow /tmp/protocol.md (pv 3).
 */
export class ReceiverSession {
  private server?: socket.TCPSocketServer;
  private conn?: socket.TCPSocketConnection;
  private cursorSocket?: socket.UDPSocket;
  private buffer: Uint8Array = new Uint8Array(0);
  private lastBytesAt: number = 0;
  private pingTimer: number = -1;
  private watchdogTimer: number = -1;
  private rotationTimer: number = -1;
  private onVideo?: VideoFrameHandler;
  private onSprite?: CursorSpriteHandler;
  private onCursor?: CursorHandler;
  private installId: string = '';
  /** P4: user-editable receiver name (hello.device). Empty = default. */
  private deviceName: string = 'HarmonyOS';

  // Cursor sequencing is per TCP session and shared by UDP + TCP paths
  // (PROTOCOL.md 6.3). Reset on every new inbound connection.
  private cursorSeq: number = -1;
  private cursorFlow: string = '';
  private cursorAcked: boolean = false;
  // Rate telemetry. Samples arrive at up to 120 Hz, so nothing here may
  // allocate — the pointer shares the JS thread with video demux.
  private cursorMsgsTotal: number = 0;
  private cursorMsgsWindow: number = 0;
  private cursorGapWorst: number = 0;
  private lastCursorAt: number = 0;
  private cursorTicks: number = 0;
  private readonly decoder: util.TextDecoder = util.TextDecoder.create('utf-8');

  // Clock sync: keep the minimum-RTT sample (PROTOCOL.md 8.1).
  private pingSentAt: number = 0;
  private bestRtt: number = Number.MAX_VALUE;
  private clockOffsetMs: number = 0;

  private readonly displayListener = (_id: number): void => {
    this.scheduleReHello();
  };
  private displayListening: boolean = false;

  private current: ReceiverState = this.freshState();

  private freshState(): ReceiverState {
    return {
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
  }

  snapshot(): ReceiverState {
    const s = this.current;
    return {
      listening: s.listening, connected: s.connected, peer: s.peer,
      helloSent: s.helloSent, helloCount: s.helloCount, welcome: s.welcome,
      streamCodec: s.streamCodec, streamWidth: s.streamWidth,
      streamHeight: s.streamHeight, streamFps: s.streamFps,
      framesReceived: s.framesReceived, videoFrames: s.videoFrames,
      controlFrames: s.controlFrames, cursorPort: s.cursorPort,
      cursorUdp: s.cursorUdp, cursorAcked: s.cursorAcked,
      cursorSeq: s.cursorSeq, cursorX: s.cursorX, cursorY: s.cursorY,
      cursorV: s.cursorV, cursorDropped: s.cursorDropped,
      cursorMsgs: s.cursorMsgs, cursorRate: s.cursorRate,
      cursorGapMs: s.cursorGapMs,
      spriteCount: s.spriteCount, spriteNote: s.spriteNote,
      touchesSent: s.touchesSent, scrollsSent: s.scrollsSent,
      clockOffsetMs: s.clockOffsetMs,
      capAgeMs: s.capAgeMs, capAgeAvgMs: s.capAgeAvgMs,
      netMs: s.netMs, encodeMs: s.encodeMs,
      telemetryFrames: s.telemetryFrames, lastCapMs: s.lastCapMs,
      drops: s.drops, encDrops: s.encDrops, netDrops: s.netDrops,
      pending: s.pending, inp50: s.inp50, inp95: s.inp95, capFps: s.capFps,
      lastMessage: s.lastMessage
    };
  }

  async start(port: number, installId: string, onVideo: VideoFrameHandler,
    onSprite?: CursorSpriteHandler, onCursor?: CursorHandler): Promise<ReceiverState> {
    this.installId = installId;
    this.onVideo = onVideo;
    this.onSprite = onSprite;
    this.onCursor = onCursor;
    try {
      this.server = socket.constructTCPSocketServerInstance();
      this.server.on('connect', (incoming: socket.TCPSocketConnection) => {
        this.onConnected(incoming);
      });
      this.server.on('error', (err: BusinessError) => {
        this.current.lastMessage = `server error code=${err.code}`;
      });
      await this.server.listen({ address: '0.0.0.0', port: port });
      this.current.listening = true;
      this.current.lastMessage = `listening on ${port}`;
      await this.startCursorChannel();
      this.startTimers();
      this.startDisplayWatch();
    } catch (error) {
      const err = error as BusinessError;
      this.current.lastMessage = `listen failed code=${err.code}, ${err.message}`;
    }
    return this.snapshot();
  }

  async stop(): Promise<void> {
    if (this.pingTimer >= 0) {
      clearInterval(this.pingTimer);
      this.pingTimer = -1;
    }
    if (this.watchdogTimer >= 0) {
      clearInterval(this.watchdogTimer);
      this.watchdogTimer = -1;
    }
    if (this.rotationTimer >= 0) {
      clearTimeout(this.rotationTimer);
      this.rotationTimer = -1;
    }
    this.stopDisplayWatch();
    if (this.cursorSocket) {
      try {
        await this.cursorSocket.close();
      } catch (error) {
        // closing an already-dead socket is harmless
      }
      this.cursorSocket = undefined;
    }
    if (this.conn) {
      try {
        await this.conn.close();
      } catch (error) {
        // same
      }
      this.conn = undefined;
    }
    if (this.server) {
      try {
        await this.server.close();
      } catch (error) {
        // same
      }
      this.server = undefined;
    }
    this.buffer = new Uint8Array(0);
    this.cursorMsgsTotal = 0;
    this.cursorMsgsWindow = 0;
    this.cursorGapWorst = 0;
    this.lastCursorAt = 0;
    this.current = this.freshState();
    this.current.lastMessage = 'stopped';
  }

  // ---------- UDP 9001 cursor side channel (receiver <- sender) ----------

  private async startCursorChannel(): Promise<void> {
    try {
      const udp = socket.constructUDPSocketInstance();
      udp.on('message', (info: socket.SocketMessageInfo) => {
        this.onCursorDatagram(info);
      });
      udp.on('error', (err: BusinessError) => {
        this.current.cursorUdp = `error code=${err.code}`;
      });
      await udp.bind({ address: '0.0.0.0', port: CURSOR_PORT });
      this.cursorSocket = udp;
      this.current.cursorPort = CURSOR_PORT;
      this.current.cursorUdp = `bound :${CURSOR_PORT}`;
    } catch (error) {
      const err = error as BusinessError;
      // Per 6.3 the channel is optional: without it the sender keeps
      // cursor messages on TCP. Never fail the whole session over this.
      this.current.cursorPort = 0;
      this.current.cursorUdp = `bind failed code=${err.code}`;
    }
  }

  private onCursorDatagram(info: socket.SocketMessageInfo): void {
    const remote = info.remoteInfo;
    const flow = remote ? `${remote.address}:${remote.port}` : 'unknown';
    let msg: CursorMessage;
    try {
      // Reused decoder: a fresh TextDecoder per datagram at 120 Hz showed up
      // as periodic JS-thread stalls, and this thread also carries video.
      const text = this.decoder.decodeToString(new Uint8Array(info.message));
      msg = JSON.parse(text) as CursorMessage;
    } catch (error) {
      return; // a malformed datagram costs nothing; the next one supersedes it
    }
    if (msg.type !== 'cursor') return; // nothing but cursor rides this port

    // A new UDP flow resets the tracker (6.3).
    if (flow !== this.cursorFlow) {
      this.cursorFlow = flow;
      this.cursorSeq = -1;
      this.cursorAcked = false;
      this.current.cursorUdp = `udp from ${flow}`;
    }
    this.acceptCursor(msg);
    if (!this.cursorAcked) {
      this.cursorAcked = true;
      this.current.cursorAcked = true;
      this.sendJson({ type: 'cursorAck' } as CursorAckMessage);
      this.current.lastMessage = 'cursorAck sent over TCP';
    }
  }

  // Shared by the UDP datagrams and the TCP cursor frames (6.3).
  private acceptCursor(msg: CursorMessage): void {
    const seq: number = msg.s ?? 0;
    if (seq <= this.cursorSeq) {
      this.current.cursorDropped++;
      return;
    }
    this.cursorSeq = seq;
    this.current.cursorSeq = seq;
    this.current.cursorX = msg.x ?? this.current.cursorX;
    this.current.cursorY = msg.y ?? this.current.cursorY;
    const v: number = msg.v ?? this.current.cursorV;
    this.current.cursorV = v;

    // Rate + jitter window (reported by 设置与诊断 → 调试控制台).
    const now: number = Date.now();
    if (this.lastCursorAt > 0) {
      const gap: number = now - this.lastCursorAt;
      // >1s is an idle pointer, not a stutter: never count it as a gap.
      if (gap > 0 && gap < 1000 && gap > this.cursorGapWorst) {
        this.cursorGapWorst = gap;
      }
    }
    this.lastCursorAt = now;
    this.cursorMsgsTotal++;
    this.cursorMsgsWindow++;
    this.current.cursorMsgs = this.cursorMsgsTotal;

    if (this.onCursor) {
      this.onCursor(this.current.cursorX, this.current.cursorY, v !== 0);
    }
  }

  // PROTOCOL.md 6.2 / upstream ReceiverServer.kt: nw/nh are mandatory;
  // ax/ay default to 0; png is base64 of a PNG kept under 24000 bytes.
  private acceptSprite(msg: ControlMessage): void {
    const png64: string = msg.png ?? '';
    const nw: number = msg.nw ?? 0;
    const nh: number = msg.nh ?? 0;
    if (png64.length === 0 || nw <= 0 || nh <= 0) return;
    let png: Uint8Array;
    try {
      png = new util.Base64Helper().decodeSync(png64);
    } catch (error) {
      return; // malformed base64 is non-fatal; the next sprite supersedes it
    }
    if (png.length === 0) return;
    const sprite: CursorSprite = {
      png: png, nw: nw, nh: nh, ax: msg.ax ?? 0, ay: msg.ay ?? 0
    };
    this.current.spriteCount++;
    this.current.spriteNote = `${png.length}B ${nw.toFixed(3)}x${nh.toFixed(3)} ` +
      `hot(${sprite.ax.toFixed(2)},${sprite.ay.toFixed(2)})`;
    hilog.info(0x4f44, 'ODSprite', 'cursorImg #%{public}d: %{public}d bytes ' +
      'nw1000=%{public}d nh1000=%{public}d ax100=%{public}d ay100=%{public}d',
      this.current.spriteCount, png.length, Math.round(nw * 1000),
      Math.round(nh * 1000), Math.round(sprite.ax * 100), Math.round(sprite.ay * 100));
    if (this.onSprite) {
      this.onSprite(sprite);
    }
  }

  // ---------- TCP session ----------

  private onConnected(incoming: socket.TCPSocketConnection): void {
    // PROTOCOL.md 1: a newcomer replaces the live sender.
    if (this.conn) {
      try {
        this.conn.close().catch(() => {});
      } catch (error) {
        // ignore
      }
    }
    this.conn = incoming;
    this.buffer = new Uint8Array(0);
    this.lastBytesAt = Date.now();
    // Sequence + ack tracker reset on every new TCP connection (6.3).
    this.cursorSeq = -1;
    this.cursorFlow = '';
    this.cursorAcked = false;
    this.current.cursorAcked = false;
    this.current.cursorSeq = -1;
    this.current.connected = true;
    this.current.peer = 'connecting...';
    this.current.helloSent = false;
    this.current.welcome = '-';
    this.current.lastMessage = 'new connection';

    incoming.on('message', (info: socket.SocketMessageInfo) => {
      this.onMessage(info.message);
    });
    incoming.on('close', () => {
      if (this.conn === incoming) {
        this.current.connected = false;
        this.current.helloSent = false;
        this.current.lastMessage = 'connection closed';
        this.conn = undefined;
        this.buffer = new Uint8Array(0);
      }
    });
    incoming.on('error', (err: BusinessError) => {
      this.current.lastMessage = `connection error code=${err.code}`;
    });

    incoming.getRemoteAddress().then((addr: socket.NetAddress) => {
      this.current.peer = `${addr.address}:${addr.port}`;
    }).catch(() => {
      this.current.peer = 'unknown peer';
    });

    this.sendHello(incoming);
  }

  private buildHello(): HelloMessage {
    const panel = display.getDefaultDisplaySync();
    const pixelsWide: number = panel.width;
    const pixelsHigh: number = panel.height;
    const scale: number = panel.densityPixels > 0 ? panel.densityPixels : 2;
    // 6.7: panel facts only. pointsWide/High is "the desktop the receiver
    // itself runs" — a phone has no such setting, so it stays absent (sending
    // the panel size there made the sender treat 2848x1276 as points and
    // shrink the canvas to a fraction of the panel).
    // The decode ceiling must be the panel, not a remembered test raster:
    // this used to be hardcoded 1152x2288 from the bring-up mock, which
    // capped the encoder at 1152 wide and produced a 1152x516 stream on a
    // 2848x1276 panel.
    return {
      type: 'hello',
      pixelsWide: pixelsWide,
      pixelsHigh: pixelsHigh,
      scale: scale,
      device: this.deviceName,
      id: this.installId,
      pv: 3,
      displayMaxFrameRate: 60,
      videoCaps: [
        { codec: 'hevc', maxWidth: pixelsWide, maxHeight: pixelsHigh, maxFrameRate: 60 }
      ],
      panel: {
        pixelsWide: pixelsWide,
        pixelsHigh: pixelsHigh,
        scale: scale
      },
      // 6.3: advertise the UDP port only while it is actually bound.
      cursorPort: this.cursorSocket ? CURSOR_PORT : 0
    };
  }

  private async sendHello(conn?: socket.TCPSocketConnection): Promise<void> {
    const target = conn ?? this.conn;
    if (!target) return;
    const hello = this.buildHello();
    const text: string = JSON.stringify(hello);
    const payload: Uint8Array = new util.TextEncoder().encodeInto(text);
    try {
      await target.send({ data: this.withLength(payload) });
      this.current.helloSent = true;
      this.current.helloCount++;
      this.current.lastMessage = `hello #${this.current.helloCount}: ` +
        `${hello.pixelsWide}x${hello.pixelsHigh}, cursorPort=${hello.cursorPort}`;
    } catch (error) {
      const err = error as BusinessError;
      this.current.lastMessage = `hello send failed code=${err.code}`;
    }
  }

  private withLength(payload: Uint8Array): ArrayBuffer {
    const framed = new Uint8Array(4 + payload.length);
    framed[0] = (payload.length >>> 24) & 0xff;
    framed[1] = (payload.length >>> 16) & 0xff;
    framed[2] = (payload.length >>> 8) & 0xff;
    framed[3] = payload.length & 0xff;
    framed.set(payload, 4);
    return framed.buffer;
  }

  private sendJson(message: Object): void {
    if (!this.conn) return;
    try {
      const text: string = JSON.stringify(message);
      const payload: Uint8Array = new util.TextEncoder().encodeInto(text);
      this.conn.send({ data: this.withLength(payload) }).catch(() => {
        // the watchdog handles a dead connection
      });
    } catch (error) {
      // best-effort control message
    }
  }

  // ---------- Re-hello on panel change (PROTOCOL.md 6.1 / 6.7) ----------

  private startDisplayWatch(): void {
    if (this.displayListening) return;
    display.on('change', this.displayListener);
    this.displayListening = true;
  }

  private stopDisplayWatch(): void {
    if (!this.displayListening) return;
    display.off('change', this.displayListener);
    this.displayListening = false;
  }

  private scheduleReHello(): void {
    if (!this.current.connected) return;
    // Official sender coalesces a burst into one rebuild. A short debounce
    // keeps a rotation gesture from producing several desktop rebuilds.
    if (this.rotationTimer >= 0) clearTimeout(this.rotationTimer);
    this.rotationTimer = setTimeout(() => {
      this.rotationTimer = -1;
      this.current.lastMessage = 'panel changed, re-sending hello';
      this.sendHello();
    }, ROTATION_DEBOUNCE_MS);
  }

  // ---------- Touch / scroll back-channel ----------

  /** phase: began | moved | ended | cancelled. x/y are normalized 0..1 over the video raster. */
  sendTouch(phase: string, x: number, y: number): void {
    if (!this.current.connected) return;
    const message: TouchMessage = {
      type: 'touch', phase: phase, x: x, y: y
    };
    if (this.bestRtt < Number.MAX_VALUE) {
      message.t = Date.now() + Math.round(this.clockOffsetMs);
    }
    this.sendJson(message);
    this.current.touchesSent++;
    hilog.info(0x4f44, 'ODTouch', '<%{public}s %{public}s %{public}s',
      phase, x.toFixed(4), y.toFixed(4));
  }

  /** dx/dy are video pixels with natural-scrolling sign (PROTOCOL.md 7). */
  sendScroll(dx: number, dy: number): void {
    if (!this.current.connected) return;
    const message: ScrollMessage = { type: 'scroll', dx: dx, dy: dy };
    this.sendJson(message);
    this.current.scrollsSent++;
  }

  /** Request an IDR when the decoder loses sync (PROTOCOL.md 5.3). */
  /**
   * PROTOCOL.md 6.1: `closing` tells the sender "the user quit the app", so
   * it ends the session instead of redialing. Without it a deliberate exit
   * looks like a dropped cable and the Mac reconnects within seconds.
   */
  sendClosing(): void {
    const msg: ClosingMessage = { type: 'closing' };
    this.sendJson(msg);
  }

  /**
   * P3: PROTOCOL.md 6.1 `sleeping` (pv 2) — device locked / app hidden. The
   * session ends but a reconnect on wake is expected, unlike `closing`.
   */
  sendSleeping(): void {
    this.sendJson({ type: 'sleeping' } as SimpleMessage);
    this.current.lastMessage = 'sleeping sent (wake reconnect expected)';
  }

  /** P4: editing the device name must re-announce hello (PROTOCOL.md 6.1). */
  setDeviceName(name: string): void {
    this.deviceName = name.length > 0 ? name : 'HarmonyOS';
    if (this.current.connected) {
      this.sendHello();
    }
  }

  /** P3: PROTOCOL.md 6.1 `stats` (free-form receiver telemetry, pv 1). */
  sendStats(avgMs: number, p95Ms: number, errors: number,
    rendered: number, cursorRate: number, note: string): void {
    const msg: StatsMessage = {
      type: 'stats', decodeAvgMs: avgMs, decodeP95Ms: p95Ms,
      decodeErrors: errors, framesRendered: rendered,
      cursorRate: cursorRate, note: note
    };
    this.sendJson(msg);
  }

  /**
   * P3: PROTOCOL.md 6.1 `pencil` (pv 3). NOTE — ArkUI's TouchObject
   * (SDK ets/component/common.d.ts:9327) exposes only type/id/x/y: no
   * pressure, azimuth, altitude or rotation. The component-level onTouch has
   * no stylus source, so this is the wire-side implementation only. Wiring a
   * real pen needs a system-level multimodalInput event or a native module.
   * We deliberately do NOT fabricate pencil samples from finger touches.
   */
  sendPencil(sample: PencilSample): void {
    const msg: PencilMessage = {
      type: 'pencil', phase: sample.phase, x: sample.x, y: sample.y,
      pressure: sample.pressure, azimuth: sample.azimuth,
      altitude: sample.altitude, rotation: sample.rotation
    };
    if (this.bestRtt < Number.MAX_VALUE) {
      msg.t = Date.now() + Math.round(this.clockOffsetMs);
    }
    this.sendJson(msg);
  }

  /** P3: PROTOCOL.md 6.1 `proximity` (pv 3), stylus hover enter/leave. */
  sendProximity(entering: boolean, x: number, y: number): void {
    const msg: ProximityMessage = {
      type: 'proximity', entering: entering, x: x, y: y
    };
    this.sendJson(msg);
  }

  sendKeyframeRequest(): void {
    this.sendJson({ type: 'kf' } as KeyframeMessage);
    this.current.lastMessage = 'keyframe requested';
  }

  /** 调试控制台：手动重发一次 hello（换过显示参数/对端重建后排查用）。 */
  resendHello(): void {
    this.sendHello();
  }

  // ---------- Liveness and framing ----------

  private startTimers(): void {
    this.pingTimer = setInterval(() => {
      if (this.current.connected && this.conn && this.current.helloSent) {
        this.sendPing();
      }
    }, PING_INTERVAL_MS);
    this.watchdogTimer = setInterval(() => {
      // Publish the cursor window before the liveness check: the panel reads
      // these four times a second and must never see a half-updated window.
      this.current.cursorRate = this.cursorMsgsWindow;
      this.current.cursorGapMs = this.cursorGapWorst;
      this.cursorMsgsWindow = 0;
      this.cursorGapWorst = 0;
      // Every 5s, one line in logcat: pointer health without a UI round-trip.
      this.cursorTicks++;
      if (this.cursorTicks % 5 === 0 && this.current.cursorRate > 0) {
        hilog.info(0x4f44, 'ODCursor',
          'rate=%{public}d/s gapMax=%{public}dms dropped=%{public}d',
          this.current.cursorRate, this.current.cursorGapMs,
          this.current.cursorDropped);
      }
      if (this.current.connected && Date.now() - this.lastBytesAt > LIVENESS_TIMEOUT_MS) {
        this.current.lastMessage = 'liveness timeout (>5s without bytes)';
        if (this.conn) {
          try {
            this.conn.close().catch(() => {});
          } catch (error) {
            // ignore
          }
        }
      }
    }, 1000);
  }

  private sendPing(): void {
    const t1: number = Date.now();
    this.pingSentAt = t1;
    const ping: PingMessage = { type: 'ping', t: t1 };
    const payload: Uint8Array = new util.TextEncoder().encodeInto(
      JSON.stringify(ping)
    );
    if (this.conn) {
      this.conn.send({ data: this.withLength(payload) }).catch(() => {
        // the watchdog handles a dead connection
      });
    }
  }

  private onPong(msg: ControlMessage): void {
    const t: number = msg.t ?? 0;
    const mt: number = msg.mt ?? 0;
    if (t === 0 || mt === 0 || t !== this.pingSentAt) return;
    const t2: number = Date.now();
    const rtt: number = t2 - t;
    if (rtt < 0 || rtt >= 2000) return; // 8.1: discard implausible samples
    if (rtt < this.bestRtt) {
      this.bestRtt = rtt;
      this.clockOffsetMs = Math.round(mt - (t + t2) / 2);
      this.current.clockOffsetMs = this.clockOffsetMs;
    }
  }

  private onMessage(data: ArrayBuffer): void {
    this.lastBytesAt = Date.now();
    const incoming = new Uint8Array(data);
    // Fast path: nothing left over, so the socket chunk can be parsed in
    // place. Wrapping an ArrayBuffer is a view, not a copy — the previous
    // always-merge version allocated and copied a full video frame per
    // packet, and that garbage is what starved the 120 Hz pointer samples
    // on the shared JS thread.
    const buf: Uint8Array = this.buffer.length === 0 ? incoming
      : this.mergeBuffer(incoming);

    let offset: number = 0;
    while (buf.length - offset >= 4) {
      const length: number = (((buf[offset] << 24) |
        (buf[offset + 1] << 16) |
        (buf[offset + 2] << 8) |
        buf[offset + 3]) >>> 0);
      if (length === 0 || length >= MAX_FRAME_BYTES) {
        this.current.lastMessage = `bad frame length ${length}`;
        this.buffer = new Uint8Array(0);
        return;
      }
      if (buf.length - offset - 4 < length) {
        break;
      }
      const payload = buf.subarray(offset + 4, offset + 4 + length);
      offset += 4 + length;
      this.current.framesReceived++;
      this.dispatch(payload);
    }
    if (offset >= buf.length) {
      this.buffer = new Uint8Array(0);
    } else {
      // Copy the tail: a socket ArrayBuffer must not be retained past this
      // callback, and a partial frame is rare enough that one copy is free.
      this.buffer = buf.slice(offset);
    }
  }

  private mergeBuffer(incoming: Uint8Array): Uint8Array {
    const merged = new Uint8Array(this.buffer.length + incoming.length);
    merged.set(this.buffer, 0);
    merged.set(incoming, this.buffer.length);
    return merged;
  }

  // PROTOCOL.md 4: JSON iff len < 32768, first byte '{', and no NUL byte.
  private isControl(payload: Uint8Array): boolean {
    if (payload.length === 0 || payload.length >= JSON_LIMIT) return false;
    if (payload[0] !== 0x7b) return false;
    for (let i = 0; i < payload.length; i++) {
      if (payload[i] === 0) return false;
    }
    return true;
  }

  private dispatch(payload: Uint8Array): void {
    if (this.isControl(payload)) {
      this.current.controlFrames++;
      this.handleControl(payload);
      return;
    }
    this.current.videoFrames++;
    const stripped: StrippedFrame = stripFrame(payload);
    if (stripped.telemetry !== null) {
      // cap/snd are on the sender's clock; clockOffsetMs maps them to ours
      // (local = sender + offset, the same sign as the ping/pong math).
      const lag: LagBreakdown = computeLag(stripped.telemetry,
        Date.now(), this.clockOffsetMs);
      this.current.encodeMs = lag.encodeMs;
      this.current.netMs = lag.netMs;
      this.current.capAgeMs = lag.capAgeMs;
      this.current.capAgeAvgMs = smooth(this.current.capAgeAvgMs,
        lag.capAgeMs, 0.2);
      this.current.lastCapMs = stripped.telemetry.capMs;
      this.current.telemetryFrames++;
    }
    if (stripped.video.length > 0 && this.onVideo) {
      this.onVideo(stripped.video);
    }
  }

  private handleControl(payload: Uint8Array): void {
    let msg: ControlMessage;
    try {
      const text: string = this.decoder.decodeToString(payload);
      msg = JSON.parse(text) as ControlMessage;
    } catch (error) {
      return; // unparseable control payload is non-fatal (PROTOCOL.md 6)
    }
    const type: string = msg.type ?? '';
    if (type === 'welcome') {
      this.current.welcome = `pv=${msg.pv ?? '?'}, min=${msg.min ?? '?'}`;
    } else if (type === 'streamConfig') {
      this.current.streamCodec = msg.codec ?? '?';
      this.current.streamWidth = msg.width ?? 0;
      this.current.streamHeight = msg.height ?? 0;
      this.current.streamFps = msg.framesPerSecond ?? 0;
      this.current.lastMessage = `streamConfig ${this.current.streamCodec} ` +
        `${this.current.streamWidth}x${this.current.streamHeight}@${this.current.streamFps}`;
    } else if (type === 'pong') {
      this.onPong(msg);
    } else if (type === 'cursor') {
      // TCP fallback path shares the same sequence tracker as UDP (6.3).
      this.acceptCursor(msg as CursorMessage);
      if (!this.cursorAcked && this.current.cursorPort === 0) {
        this.cursorAcked = true;
        this.current.cursorAcked = true;
        this.sendJson({ type: 'cursorAck' } as CursorAckMessage);
      }
    } else if (type === 'cursorImg') {
      // PROTOCOL.md 6.2: sprite bytes ride TCP (never UDP) because a PNG must
      // arrive intact. Decode base64 here and hand the raw PNG to the UI,
      // which owns PixelMap creation and rendering.
      this.acceptSprite(msg);
    } else if (type === 'updateRequired') {
      this.current.lastMessage = `updateRequired: ${msg.message ?? ''}`;
    } else if (type === 'ping') {
      // PROTOCOL.md 6.2 / 8.2: sender liveness + health counters for the
      // receiver's performance overlay. onMessage already refreshed
      // lastBytesAt, so only the counters need copying.
      this.current.drops = msg.drops ?? 0;
      this.current.encDrops = msg.encDrops ?? 0;
      this.current.netDrops = msg.netDrops ?? 0;
      this.current.pending = msg.pending ?? 0;
      this.current.inp50 = msg.inp50 ?? 0;
      this.current.inp95 = msg.inp95 ?? 0;
      this.current.capFps = msg.capFps ?? 0;
    } else if (type === 'power') {
      // PROTOCOL.md 6.6: a receiver lists "power": ["shutdown"] in hello
      // ONLY on a session it would obey, and MUST accept `power` only over the
      // direct host-to-host cable. We never advertise the capability (a
      // HarmonyOS app cannot power off the device), so ignore it explicitly
      // rather than pretending to support it.
      this.current.lastMessage = 'power ignored (not advertised)';
    }
    // Unknown types and unknown fields are ignored per PROTOCOL.md 6.
  }
}
