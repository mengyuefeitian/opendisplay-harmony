import Foundation

/// Detects a console that comes back from a screen lock or display sleep
/// while a capture stream is still attached, and asks for exactly one
/// re-attach on that edge.
///
/// ScreenCaptureKit keeps a stream object alive across a lock but stops
/// delivering frames. The capture-recovery loop only runs while `stream == nil`,
/// so a live-but-frozen stream is invisible to it: the receiver stays on the
/// pre-lock picture (a bare desktop, no menu bar, a dragged window that never
/// shows up) until the whole session times out minutes later. Unlocking does
/// not revive that stream — a fresh `startCapture` is the only cure.
///
/// Edge-triggered on purpose: returning true on every capturable tick would
/// tear down a healthy stream once per watchdog interval.
struct ConsoleCaptureWatch {
    /// `nil` until the first tick or an explicit reset, so a sender that
    /// starts on an unlocked console does not re-attach the stream it just
    /// created.
    private var wasCapturable: Bool?

    /// Feed one watchdog tick.
    /// - `canCapture`: `consoleCanCapture` right now (interactive console and
    ///   the main display awake).
    /// - `hasStream`: a capture stream is still attached. When false, the
    ///   ordinary capture-recovery loop owns the situation; don't double-drive it.
    /// - `connectionReady`: the receiver session is live.
    /// - `isExtend`: only extend mode has a virtual display to re-attach to.
    /// Returns true once, on the tick the console becomes capturable again.
    mutating func tick(canCapture: Bool, hasStream: Bool,
                       connectionReady: Bool, isExtend: Bool) -> Bool {
        let was = wasCapturable
        wasCapturable = canCapture
        guard let was, !was, canCapture,
              hasStream, connectionReady, isExtend else { return false }
        return true
    }

    /// Establish the current console state as the baseline. Called after a
    /// successful `startCapture` so a fresh stream is not re-attached on the
    /// next tick merely because the console happened to be capturable.
    mutating func reset(canCapture: Bool) {
        wasCapturable = canCapture
    }
}
