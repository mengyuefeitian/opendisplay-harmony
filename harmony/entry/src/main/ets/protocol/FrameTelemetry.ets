/**
 * PROTOCOL.md 5.1 frame telemetry.
 *
 * Every wire frame may carry a JSON prefix before the first Annex B start
 * code: {"cap":<capture ms>,"snd":<send ms>}, both on the *sender's* wall
 * clock. Combined with the clock offset measured by ping/pong (8.1) this
 * splits end-to-end latency into sender-side capture/encode, the network,
 * and our own decode/present path — the only way to tell whether a slow
 * picture is the Mac's fault or ours.
 *
 * Pure logic on purpose: no ArkUI, hilog or socket imports, so it compiles
 * with the DevEco tsc and is unit-tested off-device by tests/run.sh.
 */

export interface FrameTelemetry {
  capMs: number;
  sndMs: number;
}

export interface StrippedFrame {
  /** Annex B bytes from the first start code onwards. Empty when malformed. */
  video: Uint8Array;
  telemetry: FrameTelemetry | null;
  /** Bytes before the first start code; 0 when the frame had no prefix. */
  prefixLength: number;
}

export interface LagBreakdown {
  /** capture -> send on the sender (capture queue + encode). */
  encodeMs: number;
  /** send -> receiver arrival, one-way network. */
  netMs: number;
  /** capture -> receiver arrival; everything before local decode. */
  capAgeMs: number;
}

interface TelemetryJson {
  cap?: number;
  snd?: number;
}

/** First 4-byte Annex B start code, or -1. 3-byte codes are not valid (5.1). */
export function findStartCode(payload: Uint8Array): number {
  for (let i = 0; i + 3 < payload.length; i++) {
    if (payload[i] === 0 && payload[i + 1] === 0 &&
        payload[i + 2] === 0 && payload[i + 3] === 1) {
      return i;
    }
  }
  return -1;
}

/** The prefix is plain ASCII JSON. Decode without any platform text API. */
export function decodePrefix(bytes: Uint8Array): string {
  let out: string = '';
  for (let i = 0; i < bytes.length; i++) {
    const b: number = bytes[i];
    if (b === 0) return '';
    out += String.fromCharCode(b);
  }
  return out;
}

/** Unknown fields are ignored (5.1). A malformed prefix is non-fatal. */
export function parseTelemetry(prefix: Uint8Array): FrameTelemetry | null {
  if (prefix.length === 0) return null;
  const text: string = decodePrefix(prefix);
  if (text.length === 0 || text[0] !== '{') return null;
  try {
    const obj: TelemetryJson = JSON.parse(text) as TelemetryJson;
    const cap: number | undefined = obj.cap;
    const snd: number | undefined = obj.snd;
    if (cap === undefined || snd === undefined) return null;
    if (typeof cap !== 'number' || typeof snd !== 'number') return null;
    if (!isFinite(cap) || !isFinite(snd)) return null;
    return { capMs: cap, sndMs: snd };
  } catch (error) {
    return null;
  }
}

export function stripFrame(payload: Uint8Array): StrippedFrame {
  const at: number = findStartCode(payload);
  if (at < 0) {
    return { video: new Uint8Array(0), telemetry: null, prefixLength: 0 };
  }
  const telemetry: FrameTelemetry | null = at > 0
    ? parseTelemetry(payload.subarray(0, at)) : null;
  return {
    video: payload.subarray(at),
    telemetry: telemetry,
    prefixLength: at
  };
}

/**
 * clockOffsetMs is defined the same way as ReceiverSession's ping math:
 * local wall clock = sender wall clock + clockOffsetMs. Before the first
 * pong the offset is 0 and the numbers are only relative — clamp negatives
 * so an unsynchronised clock cannot produce a negative "latency".
 */
export function computeLag(t: FrameTelemetry, receiveLocalMs: number,
  clockOffsetMs: number): LagBreakdown {
  const senderNow: number = receiveLocalMs - clockOffsetMs;
  return {
    encodeMs: Math.max(0, t.sndMs - t.capMs),
    netMs: Math.max(0, senderNow - t.sndMs),
    capAgeMs: Math.max(0, senderNow - t.capMs)
  };
}

/** Cheap exponential moving average; a 0 history means "take the sample". */
export function smooth(previous: number, sample: number, alpha: number): number {
  if (previous <= 0) return sample;
  return previous + (sample - previous) * alpha;
}
