import Foundation

/// How long a sender keeps dialing a receiver that never answers.
///
/// Before this existed only sessions that had *once* carried a stream had a
/// grace period; a session born from a sleep notification (or from a Bonjour
/// record that never answered) retried once a second forever. A receiver that
/// stays awake but refuses the dial then showed "asleep" indefinitely, with
/// no way for the user to tell that nothing was coming back.
enum RetryBudget {
    /// A session that has already streamed: a real link died, so a short
    /// grace covers a lock screen or a momentary network drop.
    static let connectedSeconds: TimeInterval = 10
    /// A session created after the receiver announced it was sleeping: give
    /// it long enough to wake up, but not forever.
    static let awaitingWakeSeconds: TimeInterval = 10 * 60
    /// First contact with a receiver that was discovered but never answered.
    static let firstContactSeconds: TimeInterval = 60

    static func seconds(everConnected: Bool, awaitingWake: Bool) -> TimeInterval {
        if everConnected { return connectedSeconds }
        return awaitingWake ? awaitingWakeSeconds : firstContactSeconds
    }

    /// `since` is set on the first dial failure and cleared by a successful
    /// handshake. A missing start means the budget has not started yet.
    static func exhausted(since: Date?, now: Date = Date(),
                          budget: TimeInterval) -> Bool {
        guard let since else { return false }
        return now.timeIntervalSince(since) > budget
    }
}
