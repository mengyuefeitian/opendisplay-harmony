/**
 * Connection log, the counterpart of iOS/DiagnosticsLogView.swift and
 * Android/ui/LogDialog.kt. Upstream keeps a text file in Documents and shares
 * it; HarmonyOS side keeps a bounded in-memory ring so the settings page can
 * show "what this device saw while connecting" without a file provider.
 *
 * Deliberately not @State: log lines are appended from socket callbacks and
 * lifecycle hooks; the page only snapshots them when the log panel opens.
 */
export class EventLog {
  private static lines: string[] = [];
  private static readonly MAX_LINES: number = 400;

  static append(tag: string, detail: string): void {
    const now = new Date();
    const hh: string = EventLog.two(now.getHours());
    const mm: string = EventLog.two(now.getMinutes());
    const ss: string = EventLog.two(now.getSeconds());
    const ms: string = EventLog.three(now.getMilliseconds());
    EventLog.lines.push(`[${hh}:${mm}:${ss}.${ms}] ${tag} ${detail}`);
    if (EventLog.lines.length > EventLog.MAX_LINES) {
      EventLog.lines.splice(0, EventLog.lines.length - EventLog.MAX_LINES);
    }
  }

  /** Newest at the bottom, matching the official connection log view. */
  static read(): string {
    return EventLog.lines.join('\n');
  }

  static clear(): void {
    EventLog.lines = [];
  }

  private static two(n: number): string {
    return ('0' + n.toString()).slice(-2);
  }

  private static three(n: number): string {
    return ('00' + n.toString()).slice(-3);
  }
}
