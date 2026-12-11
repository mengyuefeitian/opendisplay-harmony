import AppKit
import Combine
import Sparkle
import SwiftUI

/// The menu-bar presence: a hand-managed `NSStatusItem` plus the floating
/// panel that hosts `ContentView` in "App shows in → Menu bar" mode.
///
/// This used to be SwiftUI's `MenuBarExtra(isInserted:)`, which caused two
/// problems that could not be fixed from the outside:
///
///  * **Stacking.** `MenuBarExtra`'s window lives at `NSWindow.Level.statusBar`.
///    Sparkle's update alert and its "checking for updates" progress are
///    ordinary windows, so they were pinned *underneath* the panel every time
///    — closing the panel was the only way to reach them.
///  * **Clicking.** Toggling `isInserted` off and back on (what the "Show app
///    in" switch does) left the icon in place but its window unopenable until
///    the app was relaunched: SwiftUI kept thinking the panel was still up.
///
/// A plain status item with `target/action` plus our own `NSPanel` has neither
/// behaviour: a click always lands, and the panel's level is ours to choose
/// (and to hand back to `UpdaterPresentation` when an update needs the top).
@MainActor
final class MenuBarPanel: NSObject, NSWindowDelegate {
    static let shared = MenuBarPanel()

    private static let panelSize = NSSize(width: 440, height: 540)
    private static let cornerRadius: CGFloat = 12
    private static let gapBelowMenuBar: CGFloat = 6

    private var statusItem: NSStatusItem?
    private var panel: NSPanel?
    private var updater: SPUStandardUpdaterController?
    private var iconSink: AnyCancellable?
    private var clickMonitor: Any?
    /// Set by the click monitor when it closes the panel. The status item's
    /// action runs *after* the monitor, so without this stamp the same click
    /// would reopen the panel and it could never be dismissed by its icon.
    private var lastAutoHide = Date.distantPast

    var isVisible: Bool { panel?.isVisible == true }

    /// The panel window, if built — used by `UpdaterPresentation` to tell our
    /// own windows apart from Sparkle's.
    var panelWindow: NSPanel? { panel }

    // MARK: - install / uninstall

    /// Add the status item (menu-bar mode) — idempotent.
    func install(updater: SPUStandardUpdaterController?) {
        if let updater { self.updater = updater }
        guard statusItem == nil else { return }

        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.image = Self.statusIcon(running: SenderController.shared.running)
            button.imagePosition = .imageOnly
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp])
            button.toolTip = "OpenDisplay"
        }
        statusItem = item

        // Same glyph rule the SwiftUI label used: filled while streaming.
        iconSink = SenderController.shared.$sessions
            .map { !$0.isEmpty }
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] running in
                self?.statusItem?.button?.image = Self.statusIcon(running: running)
            }

        installClickMonitor()
        Log.info("menu bar item installed")
    }

    /// Remove the status item (Dock/background mode) — idempotent.
    func uninstall() {
        iconSink = nil
        hide()
        if let statusItem { NSStatusBar.system.removeStatusItem(statusItem) }
        statusItem = nil
        panel = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        Log.info("menu bar item uninstalled")
    }

    // MARK: - show / hide

    func show() {
        guard statusItem != nil else { return }
        let panel = self.panel ?? makePanel()
        self.panel = panel
        position(panel)
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        statusItem?.button?.highlight(true)
        Log.info("menu bar panel shown at \(Int(panel.frame.minX)),\(Int(panel.frame.minY))")
    }

    func hide() {
        let wasVisible = isVisible
        panel?.orderOut(nil)
        statusItem?.button?.highlight(false)
        if wasVisible { Log.info("menu bar panel hidden") }
    }

    func toggle() {
        if isVisible { hide() } else { show() }
    }

    @objc private func statusItemClicked(_ sender: Any?) {
        if Date().timeIntervalSince(lastAutoHide) < 0.35 { return }
        toggle()
    }

    // MARK: - panel construction

    private func makePanel() -> NSPanel {
        let panel = StatusPanel(
            contentRect: NSRect(origin: .zero, size: Self.panelSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        // Above ordinary windows (that is what a menu-bar panel is), below the
        // level `UpdaterPresentation` gives Sparkle's alert.
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow

        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: Self.panelSize))
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .followsWindowActiveState
        effect.autoresizingMask = [.width, .height]
        effect.wantsLayer = true
        effect.layer?.cornerRadius = Self.cornerRadius
        effect.layer?.masksToBounds = true

        let host = NSHostingView(
            rootView: ContentView(controller: SenderController.shared, updater: updater))
        host.frame = effect.bounds
        host.autoresizingMask = [.width, .height]
        host.wantsLayer = true
        host.layer?.cornerRadius = Self.cornerRadius
        host.layer?.masksToBounds = true
        effect.addSubview(host)

        panel.contentView = effect
        panel.delegate = self
        return panel
    }

    /// Centre the panel under the status item, clipped to the screen it lives
    /// on — the same placement `MenuBarExtra` produced by itself.
    private func position(_ panel: NSPanel) {
        guard let button = statusItem?.button, let buttonWindow = button.window else {
            panel.center()
            return
        }
        let onScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let size = panel.frame.size
        var x = onScreen.midX - size.width / 2
        var y = onScreen.minY - size.height - Self.gapBelowMenuBar
        if let visible = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame {
            let minX = visible.minX + 8
            let maxX = max(minX, visible.maxX - size.width - 8)
            x = min(max(x, minX), maxX)
            y = max(y, visible.minY + 8)
        }
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    private static func statusIcon(running: Bool) -> NSImage? {
        let symbol = running ? "rectangle.on.rectangle.fill" : "rectangle.on.rectangle"
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "OpenDisplay")
        image?.isTemplate = true
        return image
    }

    // MARK: - dismissal

    private func installClickMonitor() {
        guard clickMonitor == nil else { return }
        // Clicks that land in another app never reach our windows at all, so
        // they need a global monitor. Clicks inside the panel are ignored; a
        // click on the status item is left to the action above (which closes
        // the panel itself, hence `lastAutoHide`).
        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible else { return }
                if let frame = self.panel?.frame, frame.contains(NSEvent.mouseLocation) { return }
                self.lastAutoHide = Date()
                self.hide()
            }
        }
    }

    // MARK: - NSWindowDelegate

    func windowDidResignKey(_ notification: Notification) {
        // Covers `hidesOnDeactivate` (switching to another app leaves the
        // panel hidden) — the icon must not stay lit for a closed panel.
        statusItem?.button?.highlight(false)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        statusItem?.button?.highlight(isVisible)
    }
}

/// A borderless `NSPanel` may refuse key status on some systems; the panel has
/// pickers and buttons that need it, so say so explicitly. It must never take
/// main-window status — that would turn it into a second "control window".
private final class StatusPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
