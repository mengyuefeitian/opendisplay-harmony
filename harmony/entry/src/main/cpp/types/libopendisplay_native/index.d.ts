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
  state: string;
  codecName: string;
}

export function probeHevcSupport(): boolean;
export function init(surfaceId: string, width: number, height: number): number;
export function loadStream(data: Uint8Array): number;
export function pushFrame(data: Uint8Array): number;
export function start(): number;
export function stop(): number;
export function reset(): void;
export function getStats(): DecoderStats;
