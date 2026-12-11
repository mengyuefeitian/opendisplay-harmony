import XCTest

/// A sender that never completed a handshake used to dial forever. These are
/// the budgets that retire it, so a receiver that stays awake but never opens
/// the app cannot leave a green "asleep" row spinning for hours.
final class RetryBudgetTests: XCTestCase {
    func testBudgetsBySessionKind() {
        // A dropped real stream gets the short grace the rest of the sender
        // already uses.
        XCTAssertEqual(RetryBudget.seconds(everConnected: true, awaitingWake: false), 10)
        // A sleep-wait session gets ten minutes: locking a phone is expected
        // to be temporary, but cannot be unbounded.
        XCTAssertEqual(RetryBudget.seconds(everConnected: false, awaitingWake: true), 600)
        // A receiver discovered but never answered gets one minute.
        XCTAssertEqual(RetryBudget.seconds(everConnected: false, awaitingWake: false), 60)
        // Once a handshake succeeded, the sleep-wait budget no longer applies
        // even if the flag was left set on an older sender.
        XCTAssertEqual(RetryBudget.seconds(everConnected: true, awaitingWake: true), 10)
    }

    func testExhaustionNeedsAStartAndRespectsTheClock() {
        let now = Date()
        let budget: TimeInterval = 60
        XCTAssertFalse(RetryBudget.exhausted(since: nil, now: now, budget: budget))
        XCTAssertFalse(RetryBudget.exhausted(since: now.addingTimeInterval(-59),
                                             now: now, budget: budget))
        XCTAssertTrue(RetryBudget.exhausted(since: now.addingTimeInterval(-61),
                                            now: now, budget: budget))
    }
}
