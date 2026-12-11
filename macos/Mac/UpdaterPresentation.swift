import AppKit
import Sparkle

/// Puts Sparkle's update UI where the user can actually reach it.
///
/// Sparkle draws its "checking for updates" progress, the "update available"
/// alert and the permission prompt as ordinary windows (`NSWindow.Level.normal`).
/// The menu-bar panel lives at `.statusBar` and the control window is a normal
/// window the user just clicked — either way the panel wins every time, so the
/// alert was *always* pinned underneath it and the progress was buried as well.
///
/// Promoting the whole app to `.regular` (Sparkle's documented advice for apps
/// without a Dock icon) does not change that stacking, and it has two visible
/// side effects the user paid for: a Dock icon appears, and clicking it opens a
/// second control window next to the menu-bar panel. So instead of churning the
/// activation policy we do the direct thing:
///
///  * close the menu-bar panel while update UI is on screen (it is what the
///    update replaced anyway), and
///  * lift Sparkle's own windows just above `.statusBar`, re-checking while the
///    session runs because Sparkle creates them one after another.
@MainActor
final class UpdaterPresentation {
    static let shared = UpdaterPresentation()

    /// One step above `.statusBar` — above the menu-bar panel, below
    /// `.popUpMenu` so real menus still open over the alert.
    static let updateWindowLevel = NSWindow.Level(
        rawValue: NSWindow.Level.statusBar.rawValue + 1)

    private var liftTimer: Timer?
    private var focusedFirstWindow = false
    private var activatedAt: Date?

    /// Call **before** a user-initiated check: Sparkle shows the "checking for
    /// updates…" window before any appcast item exists, so the user-driver
    /// delegate only fires once a result is known — too late for that window.
    ///
    /// `userInitiated == false` is a scheduled check. Sparkle shows those "in
    /// immediate focus … but behind other running applications or behind the
    /// app's own windows if it's currently active" — a deliberate, gentle
    /// behaviour worth keeping, so nothing is raised unless our panel is what
    /// would cover the alert.
    func promote(userInitiated: Bool) {
        guard userInitiated || MenuBarPanel.shared.isVisible else { return }
        MenuBarPanel.shared.hide()
        activatedAt = Date()
        NSApp.activate(ignoringOtherApps: true)
        if liftTimer == nil {
            let timer = Timer(timeInterval: 0.2, repeats: true) { _ in
                MainActor.assumeIsolated { UpdaterPresentation.shared.lift() }
            }
            RunLoop.main.add(timer, forMode: .common)
            liftTimer = timer
        }
        lift()
        Log.info("updater UI promoted above the control window"
                 + (userInitiated ? " (user initiated)" : " (scheduled)"))
    }

    /// The session is over (or Sparkle is about to relaunch us).
    func restore() {
        liftTimer?.invalidate()
        liftTimer = nil
        focusedFirstWindow = false
        activatedAt = nil
        // Windows that are already gone are skipped; a window Sparkle leaves
        // on screen keeps its higher level until it closes on its own.
        for window in NSApp.windows where Self.isUpdateWindow(window) && !window.isVisible {
            window.level = .normal
        }
        Log.info("updater UI finished")
    }

    /// Raise every Sparkle window that is currently on screen.
    private func lift() {
        for window in NSApp.windows where Self.isUpdateWindow(window) && window.isVisible {
            if window.level.rawValue <= NSWindow.Level.statusBar.rawValue {
                window.level = Self.updateWindowLevel
                Log.info("updater UI window raised: "
                         + NSStringFromClass(type(of: window)))
            }
            window.orderFrontRegardless()
            if !focusedFirstWindow {
                focusedFirstWindow = true
                window.makeKeyAndOrderFront(nil)
            }
        }
        // Sparkle declines to steal focus for apps without a Dock icon, so the
        // alert can show up while another app is frontmost. Re-activate for a
        // short window after the click, never fighting the user afterwards.
        if let activatedAt, Date().timeIntervalSince(activatedAt) < 3, !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    /// Sparkle's alert windows are nib-loaded, so the window's own class can be
    /// a plain `NSWindow` — the controller that owns it carries the name
    /// (`SUUpdateAlert`, `SUStatusController`, `SUUpdatePermissionPrompt`), and
    /// that is also what the nib names its custom class after. Both are checked;
    /// anything that is neither ours nor system menu-bar chrome is Sparkle's as
    /// well, since this app creates no other windows during an update.
    private static func isUpdateWindow(_ candidate: NSWindow) -> Bool {
        if candidate === MenuBarPanel.shared.panelWindow { return false }
        if candidate === MainWindow.existing { return false }

        let name = NSStringFromClass(type(of: candidate))
        // Status-item and menu chrome belongs to the system UI; lifting it
        // would draw over the menu bar itself.
        if name.hasPrefix("NSStatusBar") || name.contains("MenuWindow")
            || name.contains("Tooltip") || name.contains("Autocomplete") {
            return false
        }
        if isUpdateWindowClass(name) { return true }
        if let controller = candidate.windowController,
           isUpdateWindowClass(NSStringFromClass(type(of: controller))) {
            return true
        }
        return candidate.level.rawValue <= NSWindow.Level.statusBar.rawValue
    }

    /// Sparkle exposes no accessor for its windows; the class names are the
    /// only handle: `SUUpdateAlert`, `SUUpdateAlert2`, `SUStatusController`
    /// (progress) and `SUUpdatePermissionPrompt`.
    nonisolated static func isUpdateWindowClass(_ name: String) -> Bool {
        ["SUUpdateAlert", "SUStatusController", "SUUpdatePermissionPrompt"]
            .contains { name.contains($0) }
    }
}

/// Bridges Sparkle's user-driver callbacks to `UpdaterPresentation`.
///
/// `SPUStandardUpdaterController` holds this delegate **weakly** (its header:
/// "you are responsible for keeping them alive"), so `AppDelegate` keeps the
/// only strong reference.
final class UpdateUserDriverDelegate: NSObject, SPUStandardUserDriverDelegate {
    /// Without this Sparkle logs a warning for dockless apps that run scheduled
    /// checks while leaving gentle reminders unimplemented.
    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        // Covers scheduled checks too: an alert can surface while the control
        // window happens to be in front, with no click from the user.
        MainActor.assumeIsolated {
            UpdaterPresentation.shared.promote(userInitiated: state.userInitiated)
        }
    }

    func standardUserDriverWillFinishUpdateSession() {
        MainActor.assumeIsolated { UpdaterPresentation.shared.restore() }
    }
}
