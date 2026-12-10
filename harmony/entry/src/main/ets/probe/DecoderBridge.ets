import native from 'libopendisplay_native.so';

export interface DecoderStats {
  width: number;
  height: number;
  framesPushed: number;
  framesRendered: number;
  decodeErrors: number;
  avgMs: number;
  minMs: number;
  p95Ms: number;
  maxMs: number;
  /** OnNeedInput callback cost; should approach 0 after async feeding. */
  avgCallbackMs: number;
  maxCallbackMs: number;
  /** Wire-frame arrival -> PushInputBuffer. */
  avgFeedLagMs: number;
  /** RenderOutputBuffer call cost. */
  avgRenderMs: number;
  state: string;
  codecName: string;
}

export class DecoderBridge {
  probeHevcSupport(): boolean {
    return native.probeHevcSupport();
  }

  init(surfaceId: string, width: number, height: number): number {
    return native.init(surfaceId, width, height);
  }

  loadStream(data: Uint8Array): number {
    return native.loadStream(data);
  }

  pushFrame(data: Uint8Array): number {
    return native.pushFrame(data);
  }

  start(): number {
    return native.start();
  }

  stop(): number {
    return native.stop();
  }

  reset(): void {
    native.reset();
  }

  getStats(): DecoderStats {
    return native.getStats() as DecoderStats;
  }
}
