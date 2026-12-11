import XCTest

/// Sparkle exposes no accessor for its windows, so `UpdaterPresentation` finds
/// them by class name. Getting that list wrong is invisible at runtime — the
/// alert simply stays buried under the menu-bar panel — so the names Sparkle
/// actually ships (`SUUpdateAlert`, `SUUpdateAlert2`, `SUStatusController`,
/// `SUUpdatePermissionPrompt`) are pinned here.
final class UpdaterPresentationTests: XCTestCase {
    func testMatchesSparkleWindowClasses() {
        for name in ["SUUpdateAlert", "SUUpdateAlert2",
                     "SUStatusController", "SUUpdatePermissionPrompt"] {
            XCTAssertTrue(UpdaterPresentation.isUpdateWindowClass(name), name)
        }
    }

    func testMatchesWindowSubclasses() {
        XCTAssertTrue(UpdaterPresentation.isUpdateWindowClass("SUUpdateAlertWindow"))
        XCTAssertTrue(UpdaterPresentation.isUpdateWindowClass("_TtC8Sparkle15SUStatusController"))
    }

    func testIgnoresEverythingElse() {
        for name in ["NSWindow", "NSPanel", "NSStatusBarWindow",
                     "SwiftUI.AppKitWindow", "SUUpdater"] {
            XCTAssertFalse(UpdaterPresentation.isUpdateWindowClass(name), name)
        }
    }
}
