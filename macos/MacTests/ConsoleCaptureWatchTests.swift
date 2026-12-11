import XCTest

/// A lock used to leave a live-but-silent SCK stream stuck on the pre-lock
/// desktop until the session timed out minutes later. These lock in the
/// edge-triggered signal that re-attaches it once, and only once.
final class ConsoleCaptureWatchTests: XCTestCase {
    func testFirstTickIsABaselineNotAnEdge() {
        var watch = ConsoleCaptureWatch()
        // Starts capturable, no lock in between: a just-created stream must
        // not be torn down on the very next watchdog tick.
        XCTAssertFalse(watch.tick(canCapture: true, hasStream: true,
                                  connectionReady: true, isExtend: true))
        XCTAssertFalse(watch.tick(canCapture: true, hasStream: true,
                                  connectionReady: true, isExtend: true))
    }

    func testLockThenUnlockFiresExactlyOnce() {
        var watch = ConsoleCaptureWatch()
        XCTAssertFalse(watch.tick(canCapture: true, hasStream: true,
                                  connectionReady: true, isExtend: true))
        // Screen locks: SCK keeps the stream but stops delivering frames.
        XCTAssertFalse(watch.tick(canCapture: false, hasStream: true,
                                  connectionReady: true, isExtend: true))
        XCTAssertFalse(watch.tick(canCapture: false, hasStream: true,
                                  connectionReady: true, isExtend: true))
        // User unlocks: this tick must re-attach the frozen stream.
        XCTAssertTrue(watch.tick(canCapture: true, hasStream: true,
                                 connectionReady: true, isExtend: true))
        // Subsequent capturable ticks must not re-attach again.
        XCTAssertFalse(watch.tick(canCapture: true, hasStream: true,
                                  connectionReady: true, isExtend: true))
        XCTAssertFalse(watch.tick(canCapture: true, hasStream: true,
                                  connectionReady: true, isExtend: true))
    }

    func testNoLiveStreamIsLeftToTheRecoveryLoop() {
        var watch = ConsoleCaptureWatch()
        XCTAssertFalse(watch.tick(canCapture: false, hasStream: false,
                                  connectionReady: true, isExtend: true))
        // The ordinary capture-recovery loop owns a dead stream; firing here
        // too would race it into two concurrent startCapture calls.
        XCTAssertFalse(watch.tick(canCapture: true, hasStream: false,
                                  connectionReady: true, isExtend: true))
    }

    func testNoSessionOrMirrorModeDoesNotFire() {
        var watch = ConsoleCaptureWatch()
        XCTAssertFalse(watch.tick(canCapture: false, hasStream: true,
                                  connectionReady: false, isExtend: true))
        XCTAssertFalse(watch.tick(canCapture: true, hasStream: true,
                                  connectionReady: false, isExtend: true))
        // Mirror mode has no virtual display to re-attach to.
        var mirror = ConsoleCaptureWatch()
        XCTAssertFalse(mirror.tick(canCapture: false, hasStream: true,
                                   connectionReady: true, isExtend: true))
        XCTAssertFalse(mirror.tick(canCapture: true, hasStream: true,
                                   connectionReady: true, isExtend: false))
    }

    func testResetOnAnUnlockedConsoleDoesNotFire() {
        var watch = ConsoleCaptureWatch()
        // startCapture succeeded while the console was capturable: the next
        // tick must not tear down the just-created stream.
        watch.reset(canCapture: true)
        XCTAssertFalse(watch.tick(canCapture: true, hasStream: true,
                                  connectionReady: true, isExtend: true))
    }

    func testStreamCreatedWhileLockedStillFiresOnUnlock() {
        var watch = ConsoleCaptureWatch()
        XCTAssertFalse(watch.tick(canCapture: false, hasStream: true,
                                  connectionReady: true, isExtend: true))
        // startCapture succeeded on the still-locked console (the exact bug
        // case): it produced a live stream with no frames. The unlock edge
        // after this reset must still re-attach it.
        watch.reset(canCapture: false)
        XCTAssertTrue(watch.tick(canCapture: true, hasStream: true,
                                 connectionReady: true, isExtend: true))
    }

    func testDisplaySleepWakeUsesTheSameEdge() {
        var watch = ConsoleCaptureWatch()
        XCTAssertFalse(watch.tick(canCapture: true, hasStream: true,
                                  connectionReady: true, isExtend: true))
        // A sleeping main display reads as non-capturable too.
        XCTAssertFalse(watch.tick(canCapture: false, hasStream: true,
                                  connectionReady: true, isExtend: true))
        XCTAssertTrue(watch.tick(canCapture: true, hasStream: true,
                                 connectionReady: true, isExtend: true))
    }
}
