import SwiftUI
import Network
import Combine
import Sparkle

/// How the app presents itself. One bundle, switched at runtime via the
/// activation policy — like Raycast/Hammerspoon style background agents.
enum AppPresentation: String, CaseIterable {
    case menuBar, dock, background

    var label: String {
        switch self {
        // `Text(label)` takes a String, which SwiftUI shows verbatim — the
        // lookup has to happen here, not at the call site.
        case .menuBar: return String(localized: "Menu bar")
        case .dock: return String(localized: "Dock")
        case .background: return String(localized: "Background only")
        }
    }
}

@main
struct OpenSidecarMacApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    // No SwiftUI scene drives the UI: both presentations (menu-bar panel and
    // control window) are AppKit objects owned by the delegate. `MenuBarExtra`
    // used to host the panel, but its window sits above Sparkle's update alert
    // and its icon went dead after the "Show app in" switch — see
    // `MenuBarPanel` for the full story.
    var body: some Scene {
        Settings { EmptyView() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // Sparkle's standard updater. `startingUpdater: true` boots the updater
    // immediately so scheduled background checks (SUEnableAutomaticChecks)
    // run; the menu item drives manual "Check for Updates…". Held for the
    // app's lifetime here so every window (menu bar + control window) shares
    // one updater instance.
    //
    // The user-driver delegate is stored here because Sparkle only references
    // it weakly. It promotes the app to `.regular` while update UI is on
    // screen — a dockless app otherwise renders Sparkle's alert and its
    // "checking" progress behind the control window, where they cannot be
    // reached without closing it first.
    private let updateUserDriverDelegate: UpdateUserDriverDelegate
    let updater: SPUStandardUpdaterController

    override init() {
        let delegate = UpdateUserDriverDelegate()
        updateUserDriverDelegate = delegate
        updater = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: delegate)
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hand the updater to the control window, which is built outside the
        // SwiftUI App scene (NSHostingView), so it can offer the same button.
        MainWindow.updater = updater
        let presentation = SenderController.shared.presentation
        NSApp.setActivationPolicy(presentation == .dock ? .regular : .accessory)
        if presentation == .menuBar {
            MenuBarPanel.shared.install(updater: updater)
        } else {
            MainWindow.show()
        }
    }

    // Background/Dock modes: opening the app again (Spotlight, Finder, Dock
    // click) brings up the control window — Hammerspoon-style. In menu-bar
    // mode the same gesture pops the panel open instead of adding a *second*
    // window with the same content next to it.
    func applicationShouldHandleReopen(_ sender: NSApplication,
                                       hasVisibleWindows: Bool) -> Bool {
        if SenderController.shared.presentation == .menuBar {
            MenuBarPanel.shared.show()
        } else {
            MainWindow.show()
        }
        return false
    }

    // Drop the hdc port forwards this app owns: hdc would otherwise keep
    // them after a quit, and a later launch would reuse a port that no
    // longer answers.
    func applicationWillTerminate(_ notification: Notification) {
        SenderController.shared.shutdown()
    }
}

/// The control panel as a regular window, for Dock/background presentation.
@MainActor
enum MainWindow {
    private static var window: NSWindow?
    // Set once at launch by AppDelegate so the control window can share the
    // app's single Sparkle updater.
    static var updater: SPUStandardUpdaterController?

    static func show() {
        if window == nil {
            let w = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 440, height: 540),
                styleMask: [.titled, .closable, .miniaturizable],
                backing: .buffered, defer: false)
            w.title = "OpenDisplay"
            w.contentView = NSHostingView(
                rootView: ContentView(controller: SenderController.shared,
                                      updater: updater))
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Menu-bar mode shows the same content in the status-item panel; keeping
    /// this window around as well is what gave users two identical windows.
    static func hide() {
        window?.orderOut(nil)
    }

    /// The window, if this session ever built one — used to tell our own
    /// windows apart from Sparkle's while lifting the update UI.
    static var existing: NSWindow? { window }
}

enum ConnectionTarget: Hashable {
    case usb(udid: String?)           // wired via built-in usbmuxd; nil = first device
    case hdc(serial: String, localPort: UInt16)  // HarmonyOS via hdc fport to :9000
    case wifi(NWBrowser.Result)       // discovered via Bonjour

    /// Stable identity for sessions and persistence — survives Bonjour
    /// re-discovery (fresh NWBrowser.Result) and USB replugs (new DeviceID).
    var sessionID: String {
        switch self {
        case .usb(let udid): return "usb:\(udid ?? "first")"
        case .hdc(let serial, _): return "hdc:\(serial)"
        case .wifi(let result):
            if case .service(let name, _, _, _) = result.endpoint { return "wifi:\(name)" }
            return "wifi:unknown"
        }
    }

    /// The hdc connect key when this target rides the cable through hdc,
    /// nil for the other transports.
    var hdcSerial: String? {
        if case .hdc(let serial, _) = self { return serial }
        return nil
    }
}

/// One connected (or connecting) device: its target, its sender pipeline,
/// and the per-device status the UI shows. Each session owns a full pipeline
/// — virtual display, capture, encoder, socket — so devices are independent:
/// one disconnecting never stalls the others.
@MainActor
final class DeviceSession: ObservableObject, Identifiable {
    nonisolated let id: String
    let target: ConnectionTarget
    let name: String
    let sender: MacSender

    @Published var status = String(localized: "Starting…")
    // What `status` means, kept separate from the text: the row's dot is
    // coloured from this, never from the wording (see SessionPhase).
    @Published var phase: SessionPhase = .info
    @Published var framesSent = 0
    // The sender's start() threw: the pipeline is freed, only this row's
    // error text remains. A failed session must never swallow a fresh
    // connect for its device the way a live one does.
    @Published var failed = false
    // Receiver's per-install identity (from hello) — the key for recognizing
    // the same physical device across USB and WiFi.
    var deviceID: String?
    // "iPhone" / "iPad" from hello — naming fallback while (or in case)
    // lockdown hasn't resolved the device's real name.
    var deviceKind: String?
    // Power actions the receiver offers on the live path (PROTOCOL.md 6.6).
    // Every hello replaces it, so it follows the session on and off the cable.
    @Published var powerActions: [PowerAction] = []
    // `target` names the identity the session was created for; the live
    // transport can migrate (cable-in upgrade, unplug failover) — these
    // track where the sender actually is right now.
    @Published var onUSB: Bool
    // The udid the session is (or was last) cabled through, so a usbmuxd
    // detach can be matched back to this session for failover.
    var usbUDID: String?
    // The Bonjour service name this session was started from or failed over
    // to. Kept because browse results routinely arrive without their TXT
    // record (no install id to match on) and the USB device is detached
    // after a failover — the name is then the only link between the session
    // and its service row.
    var wifiServiceName: String?
    // The hdc serial this session belongs to. `target` names the identity the
    // session was created for and never changes, so a session that moves onto
    // hdc later (WiFi → cable) records the serial here; without it the next
    // unplug could not find this session to fail back.
    var homeHDCSerial: String?

    /// The hdc serial this session answers to, however it got there.
    var hdcSerial: String? { homeHDCSerial ?? target.hdcSerial }

    /// The device's identity — the same string whichever transport serves it.
    ///
    /// Created as `id` (a transport placeholder, `hdc:<serial>` or
    /// `wifi:<name>`) and promoted to `d:<installID>` by the first handshake,
    /// because that is the first moment the receiver tells us who it is. Every
    /// lookup, every opt-out and every auto-connect decision reads this, never
    /// `target`, so a phone that moves between cable and WiFi keeps one
    /// identity throughout.
    private(set) var key: String

    /// The key macOS remembers this device's screen position under. Also
    /// transport-independent, but derived separately: it must be stable for a
    /// device seen on WiFi before the cable ever appeared (see
    /// `Hdc.displayIdentityKey`).
    let displayIdentity: String

    // The live TCP path runs over a cable (Thunderbolt Bridge / Ethernet)
    // rather than WiFi — reported by the sender once connected.
    @Published var wired = false

    // The live socket is an hdc port forward, not a Bonjour service or a
    // usbmuxd cable; tracked separately so the row's label is honest.
    @Published var onHDC = false

    var transportLabel: String { onHDC ? "HDC" : onUSB ? "USB" : wired ? "Cable" : "WiFi" }

    // The Display size control (extend only): the choice for this device
    // and what each choice gives on it, from the latest hello.
    private var lastHello: PhoneInfo?
    @Published private(set) var displaySize: DisplaySize = .default
    @Published private(set) var displaySizeOutcomes: [DisplaySizeOutcome] = []

    func helloArrived(_ info: PhoneInfo) {
        lastHello = info
        refreshDisplaySize()
    }

    func setDisplaySize(_ size: DisplaySize) {
        guard let info = lastHello else { return }
        sender.setDisplaySize(size, for: info)
        refreshDisplaySize()
    }

    /// Also called when the picker opens: the outcomes can change without a
    /// hello (an HEVC failure, a refused 2x mode).
    func refreshDisplaySize() {
        guard let info = lastHello else { return }
        displaySize = DisplaySizeStore.load(key: sender.displaySizeKey(for: info))
        let outcomes = sender.displaySizeOutcomes(for: info)
        if outcomes != displaySizeOutcomes { displaySizeOutcomes = outcomes }
    }

    func adoptKey(_ canonical: String) { key = canonical }

    /// The key the auto-connect gates are keyed by (`usbDisabled`,
    /// `hdcOptOut`): those answer "may I use this *transport*", which is a
    /// narrower question than "is this the same device".
    var transportKey: String { target.sessionID }

    init(id: String, target: ConnectionTarget, name: String, sender: MacSender,
         displayIdentity: String) {
        self.id = id
        self.target = target
        self.name = name
        self.sender = sender
        self.key = id
        self.displayIdentity = displayIdentity
        if case .usb(let udid) = target {
            onUSB = true
            usbUDID = udid
        } else {
            onUSB = false
        }
        if case .hdc = target { onHDC = true }
        homeHDCSerial = target.hdcSerial
    }
}

@MainActor
final class SenderController: ObservableObject {
    static let shared = SenderController()

    @Published var presentation = AppPresentation(
        rawValue: UserDefaults.standard.string(forKey: "presentation") ?? "") ?? .menuBar {
        didSet {
            UserDefaults.standard.set(presentation.rawValue, forKey: "presentation")
            NSApp.setActivationPolicy(presentation == .dock ? .regular : .accessory)
            // Rebuild the menu-bar presence from scratch on every switch: a
            // status item that is only toggled off and on is what used to leave
            // the icon unresponsive until relaunch.
            if presentation == .menuBar {
                MenuBarPanel.shared.install(updater: MainWindow.updater)
                MainWindow.hide()
            } else {
                MenuBarPanel.shared.uninstall()
            }
            // Never strand the user without UI: leaving menu-bar mode opens
            // the window immediately.
            if presentation != .menuBar { MainWindow.show() }
        }
    }

    @Published var sessions: [DeviceSession] = []
    @Published var discovered: [NWBrowser.Result] = []
    // Every cabled device: usbmuxd's iPhones and iPads plus Android devices
    // in accessory mode (udid `aoa:<serial>`). The connection policy treats
    // them alike.
    @Published var usbDevices: [UsbmuxDevice] = []
    private var usbmuxDevices: [UsbmuxDevice] = []
    private var accessoryDevices: [UsbmuxDevice] = []
    // HarmonyOS devices reachable through hdc's USB port forward. Kept apart
    // from usbDevices: their dial target is a loopback TCP port, not usbmuxd.
    @Published var hdcDevices: [HdcDevice] = []
    @Published var hdcAvailable = Hdc.executableURL() != nil
    // `-host x.x.x.x` / `-port n` bypass usbmuxd with a manual TCP endpoint
    // (debugging escape hatch, e.g. an iproxy or SSH tunnel).
    @Published var host = UserDefaults.standard.string(forKey: "host") ?? "127.0.0.1"
    @Published var port = UserDefaults.standard.string(forKey: "port") ?? "9000"
    // `-mode mirror` / `-mode extend` launch argument also works.
    @Published var mode = CaptureMode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .extend
    @Published var quality = StreamQuality(rawValue: UserDefaults.standard.string(forKey: "quality") ?? "") ?? .best {
        didSet { UserDefaults.standard.set(quality.rawValue, forKey: "quality") }
    }

    var running: Bool { !sessions.isEmpty }

    private var browser: NWBrowser?
    /// Local Network access is off for this app. macOS has no API to ask,
    /// but a browse it blocks waits with a policy-denied error.
    @Published private(set) var localNetworkDenied = false
    private var browserRestart: Task<Void, Never>?
    private var browserRestartDelay = Duration.seconds(2)
    private var lastLoggedBrowserState = ""
    private var lastLoggedReceivers: [String]?
    private var usbWatcher: UsbmuxDeviceWatcher?
    private var accessoryWatcher: AccessoryDeviceWatcher?
    private var hdcWatcher: HdcDeviceWatcher?

    // Connection policy — one session per physical device, and the cable
    // wins whenever it's available (lower, steadier latency than WiFi):
    //
    //  - USB devices connect on attach ("plug in and go") unless the user
    //    explicitly disconnected them once (usbDisabled).
    //  - Plugging the cable in while the device streams over WiFi migrates
    //    the live session onto USB; unplugging it fails over to WiFi when
    //    the device's service is visible — otherwise the session ends after
    //    the usual grace. Migrations swap only the socket (switchTransport):
    //    the virtual display survives, so no screen flash, no window
    //    reshuffle — the earlier no-switching policy existed because
    //    migration used to mean destroying and recreating the session.
    //  - WiFi devices this Mac has streamed with reconnect on sight, at any
    //    time — not just in a launch window (see `isKnownDevice`).
    // `-autostart NO` disables all auto-connecting, including migrations.
    private var usbDisabled = Set(UserDefaults.standard.stringArray(forKey: "usbDisabled") ?? []) {
        didSet { UserDefaults.standard.set(Array(usbDisabled), forKey: "usbDisabled") }
    }
    private var wifiRemembered = Set(UserDefaults.standard.stringArray(forKey: "wifiRemembered") ?? []) {
        didSet { UserDefaults.standard.set(Array(wifiRemembered), forKey: "wifiRemembered") }
    }
    // Install ids the user disconnected by hand. Keyed by install id, not by
    // service name, so a rename cannot resurrect a device someone deliberately
    // turned off — and so the same record covers the cable and the WiFi side
    // of one phone.
    private var wifiOptOut = Set(UserDefaults.standard.stringArray(forKey: "wifiOptOut") ?? []) {
        didSet { UserDefaults.standard.set(Array(wifiOptOut), forKey: "wifiOptOut") }
    }
    // Install id learned from each USB device's hello, persisted, so the
    // same hardware is recognized across transports even when the user
    // renamed the advertised service. @Published so the device list regroups
    // the moment an identity is learned.
    @Published private var installIDByUDID: [String: String] =
        UserDefaults.standard.dictionary(forKey: "installIDByUDID") as? [String: String] ?? [:] {
        didSet { UserDefaults.standard.set(installIDByUDID, forKey: "installIDByUDID") }
    }
    // The same identity map for hdc-attached HarmonyOS devices (keyed by the
    // hdc connect key), so one physical device is recognized across hdc and
    // WiFi instead of showing up as two rows.
    @Published private var installIDByHDCSerial: [String: String] =
        UserDefaults.standard.dictionary(forKey: "installIDByHDCSerial") as? [String: String] ?? [:] {
        didSet {
            UserDefaults.standard.set(installIDByHDCSerial, forKey: "installIDByHDCSerial")
        }
    }
    // The name the receiver last called itself, per hdc serial.
    //
    // iOS can read `DeviceName` from lockdownd at any time, so a rename shows
    // up as soon as the device re-enumerates. hdc has no equivalent query — the
    // name a user sets lives only in the receiver app and arrives in `hello` —
    // so without this the row falls back to the serial (or the product name)
    // until the next successful handshake, which is exactly when the user
    // renamed it and therefore is not connected. Persisting the last known
    // name keeps the row meaningful across a rename, a reboot and a reinstall.
    @Published private var lastNameByHDCSerial: [String: String] =
        UserDefaults.standard.dictionary(forKey: "lastNameByHDCSerial") as? [String: String] ?? [:] {
        didSet {
            UserDefaults.standard.set(lastNameByHDCSerial, forKey: "lastNameByHDCSerial")
        }
    }
    private let autoConnectEnabled = UserDefaults.standard.object(forKey: "autostart") == nil
        || UserDefaults.standard.bool(forKey: "autostart")

    // Every known device auto-connects whenever it shows up, not just in a
    // launch window: a headless Mac boots first and the phone is switched on
    // later, and nobody is there to tap Connect. `isKnownDevice` is what keeps
    // this from grabbing a stranger's receiver — history, by install id.
    // Services whose Bonjour record is currently seen over the direct
    // host-to-host cable. Plugging that cable in is a deliberate act, so a
    // record newly gaining such an interface connects like a cabled iPhone
    // does; a known receiver connects on sight either way.
    private var onDirectCable: Set<String> = []
    // Service names the user disconnected while cabled. The record can
    // vanish and return without a replug (the receiver's display sleeps and
    // wakes, it restarts), and a cable-only receiver's unplug looks the
    // same, so the opt-out simply holds until the user connects by hand.
    // In memory: a relaunched sender starts fresh.
    private var cableOptOut: Set<String> = []
    // Accessory-mode devices whose receiver app quit (`closing`). Dialing one
    // opens the app again, so the next wired-list change must not redial it:
    // the opt-out holds until the device is unplugged or the user connects it.
    // In memory, like cableOptOut.
    private var receiverClosedOnCable: Set<String> = []
    // hdc-attached devices the user disconnected by hand. Deliberately in
    // memory, unlike the usbmux/AOA opt-out: a headless Mac (a mini with no
    // display, the phone acting as the only screen) has no way to click
    // "Connect" again, so a persisted opt-out would leave the device dark
    // until someone plugged in a monitor. A restart clears it.
    private var hdcOptOut: Set<String> = []
    // Last loopback port seen per serial. A change means the device
    // re-enumerated and the session's socket is stale (see
    // `hdcDevicesChanged`).
    private var hdcPorts: [String: UInt16] = [:]
    /// Last skip reason per serial, purely to keep the 2 s poll from repeating
    /// the same line forever.
    private var hdcSkipNote: [String: String] = [:]
    /// Same for WiFi services: a receiver that stays visible and unconnected
    /// must say why in the log, once per change of reason.
    private var wifiSkipNote: [String: String] = [:]
    // hdc has no attach callback: the watcher polls `hdc list targets` every
    // 2s. See `HdcPresence` for why a disappearance needs two consecutive
    // polls, and why the affected session must be ended explicitly.
    private var hdcPresence = HdcPresence()
    // Every service seen on the cable this run: a Disconnect counts as a
    // cable opt-out even while the record is briefly gone (receiver asleep).
    private var everOnCable: Set<String> = []

    init() {
        startBrowsing()
        usbWatcher = UsbmuxDeviceWatcher { [weak self] devices in
            self?.usbmuxDevices = devices
            self?.wiredDevicesChanged()
        }
        accessoryWatcher = AccessoryDeviceWatcher { [weak self] devices in
            self?.accessoryDevices = devices
            self?.wiredDevicesChanged()
        }
        hdcWatcher = HdcDeviceWatcher { [weak self] devices, available in
            guard let self else { return }
            self.hdcDevicesChanged(devices, available: available)
        }
        Task { @MainActor in
            // One pass after the first discovery round has landed, so a
            // cabled device is dialed before its Bonjour twin is considered.
            try? await Task.sleep(for: .seconds(2))
            self.autoConnect()
        }
    }

    /// Release the port forwards hdc holds on this app's behalf.
    func shutdown() {
        hdcWatcher?.stop()
        hdcWatcher = nil
    }

    private func startBrowsing() {
        // TXT records carry the receiver's install id (new receivers).
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: "_opensidecar._tcp", domain: nil), using: .tcp)
        browser.stateUpdateHandler = { [weak self, weak browser] state in
            DispatchQueue.main.async {
                guard let self, let browser, self.browser === browser else { return }
                self.browserStateChanged(state)
            }
        }
        browser.browseResultsChangedHandler = { [weak self] results, _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.discovered = Array(results)
                self.logDiscoveredReceivers()
                self.endSessionsWhoseServiceVanished()
                self.autoConnect()
                self.connectNewlyCabled()
            }
        }
        browser.start(queue: .main)
        self.browser = browser
    }

    /// A browse that fails or is blocked shows no devices and logged nothing
    /// (#463): say why, and start over after a failure, which is final.
    private func browserStateChanged(_ state: NWBrowser.State) {
        let line: String
        switch state {
        case .ready:
            localNetworkDenied = false
            browserRestartDelay = .seconds(2)
            line = "WiFi discovery: browsing for receivers"
        case .waiting(let error):
            localNetworkDenied = Self.isPolicyDenied(error)
            line = localNetworkDenied
                ? "WiFi discovery: blocked, Local Network access is off for this app"
                    + " (System Settings > Privacy & Security > Local Network)"
                : "WiFi discovery: waiting (\(error))"
        case .failed(let error):
            localNetworkDenied = Self.isPolicyDenied(error)
            let delay = browserRestartDelay
            browserRestartDelay = min(delay * 2, .seconds(60))
            browser?.cancel()
            browserRestart?.cancel()
            browserRestart = Task { [weak self] in
                try? await Task.sleep(for: delay)
                guard let self, !Task.isCancelled else { return }
                self.startBrowsing()
            }
            line = "WiFi discovery: failed (\(error)), restarting in \(delay.components.seconds)s"
        default:
            return
        }
        // A browser can flap between the same states; log only a change.
        guard line != lastLoggedBrowserState else { return }
        lastLoggedBrowserState = line
        Log.info(line)
    }

    private static func isPolicyDenied(_ error: NWError) -> Bool {
        if case .dns(let code) = error { return code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) }
        return false
    }

    /// Which receivers the browse sees, logged when the set changes, so a
    /// report with an empty device list shows whether anything answered.
    private func logDiscoveredReceivers() {
        let names = discovered.compactMap { serviceName(of: $0) }.sorted()
        guard names != lastLoggedReceivers else { return }
        lastLoggedReceivers = names
        Log.info(names.isEmpty
                 ? "WiFi discovery: no receivers found"
                 : "WiFi discovery: found \(names.joined(separator: ", "))")
    }

    // MARK: - Physical-device identity

    private func serviceName(of result: NWBrowser.Result) -> String? {
        if case .service(let name, _, _, _) = result.endpoint { return name }
        return nil
    }

    private func txtID(of result: NWBrowser.Result) -> String? {
        if case .bonjour(let txt) = result.metadata { return txt["id"] }
        return nil
    }

    /// Same hardware? Strong match: the service's install id equals the id
    /// this USB device announced in a (past or present) hello. Fallback for
    /// old receivers: lockdown device name equals the service name.
    private func sameDevice(_ result: NWBrowser.Result, _ device: UsbmuxDevice) -> Bool {
        if let id = txtID(of: result), installIDByUDID[device.udid] == id { return true }
        if let name = serviceName(of: result), let usbName = device.name,
           usbName == name { return true }
        return false
    }

    /// The session (over either transport) already serving this USB device.
    /// A failed session serves nothing — it must not block auto-connecting
    /// the same physical device over the other transport.
    private func activeSession(coveringUSB device: UsbmuxDevice) -> DeviceSession? {
        if let direct = session(for: "usb:\(device.udid)"), !direct.failed { return direct }
        return sessions.first { s in
            guard !s.failed, case .wifi(let result) = s.target else { return false }
            if let id = installIDByUDID[device.udid],
               s.deviceID == id || txtID(of: result) == id { return true }
            return serviceName(of: result) != nil && device.name == serviceName(of: result)
        }
    }

    /// Same hardware for an hdc-attached HarmonyOS device.
    ///
    /// Identity is the install id the receiver announced in a hello, matched
    /// against the TXT record of the WiFi service — never a name. `device.name`
    /// is the *model* (`HUAWEI Pura 80 Pro`), which two phones share, and the
    /// service name is whatever the user last renamed the phone to, so
    /// comparing either one merges unrelated devices and splits the same
    /// device across a rename. When there is no id yet (never connected, or an
    /// old receiver without TXT) the two rows simply stay separate: a spare
    /// row is honest, a merged one is not.
    private func sameDevice(_ result: NWBrowser.Result, _ device: HdcDevice) -> Bool {
        Hdc.sameHardware(installID: installIDByHDCSerial[device.serial],
                         advertisedID: txtID(of: result))
    }

    /// The session (over any transport) already serving this hdc device.
    /// Matched on the connect key and the install id — the two identifiers
    /// hdc actually provides — never on a name. A rename on the phone changes
    /// only the name, so it cannot make the sender think a second device
    /// arrived and dial it again.
    private func activeSession(coveringHDC device: HdcDevice) -> DeviceSession? {
        if let direct = session(for: "hdc:\(device.serial)"), !direct.failed { return direct }
        // A session keyed by the install id has no serial in its key, but it
        // recorded the connect key when it moved onto the wire.
        if let live = sessions.first(where: { !$0.failed && $0.hdcSerial == device.serial }) {
            return live
        }
        guard let installID = installIDByHDCSerial[device.serial] else { return nil }
        return sessions.first { s in !s.failed && s.deviceID == installID }
    }

    /// The session (over either transport) already serving this WiFi service.
    /// Failed sessions are excluded for the same reason as above.
    private func activeSession(coveringWiFi result: NWBrowser.Result) -> DeviceSession? {
        if let name = serviceName(of: result), let direct = session(for: "wifi:\(name)"),
           !direct.failed {
            return direct
        }
        return sessions.first { s in
            guard !s.failed else { return false }
            if let id = txtID(of: result), s.deviceID == id { return true }
            switch s.target {
            case .usb(let udid):
                if let udid, let device = usbDevices.first(where: { $0.udid == udid }),
                   sameDevice(result, device) { return true }
            case .hdc(let serial, _):
                if let device = hdcDevices.first(where: { $0.serial == serial }),
                   sameDevice(result, device) { return true }
            case .wifi:
                // Never let one WiFi service claim another.
                return false
            }
            // Browse results routinely lack their TXT record and the wired
            // device is gone after a failover — the service name is then
            // the only remaining link to the session.
            let name = serviceName(of: result)
            return name != nil && (name == s.wifiServiceName || name == s.name)
        }
    }

    // MARK: - Connection policy

    /// hdc device list changed: publish it, notice a real unplug, then try to
    /// connect whatever is ready.
    private func hdcDevicesChanged(_ devices: [HdcDevice], available: Bool) {
        let ready = Set(devices.filter(\.ready).map(\.serial))
        // A serial that just left the ready set is an unplug or a reset. Try
        // the WiFi side on the *first* missed poll — 2s, not the 4s the
        // absence threshold needs — because the receiver is still advertising
        // and a session that reaches it never dies. `hdcPresence` keeps the
        // two-poll rule for the cases where there is nothing to fall back to,
        // so a single empty `hdc list` still cannot end a healthy session.
        let previouslyReady = hdcPresence.ready
        let vanished = previouslyReady.subtracting(ready)
        for serial in vanished {
            guard let session = sessions.first(where: { $0.hdcSerial == serial })
            else { continue }
            failoverToWiFi(session)
        }
        for serial in hdcPresence.update(ready: ready) {
            guard let session = sessions.first(where: { $0.hdcSerial == serial })
            else { continue }
            // Already moved to WiFi on the first missed poll: the transport is
            // no longer hdc, so this is not a departure at all.
            guard session.onHDC else { continue }
            Log.info("hdc device \(serial) gone — ending session \(session.id)")
            end(session)
            // A cable that was pulled and put back is a fresh attach: forget
            // the opt-out so the replug auto-connects with nobody touching
            // the screen. (Clearing it only here — not on a port change —
            // keeps a deliberate Disconnect in force while the cable stays in.)
            hdcOptOut.remove("hdc:\(serial)")
            hdcSkipNote.removeValue(forKey: "hdc:\(serial)")
        }
        // A rebuilt forward means the device re-enumerated: renamed on the
        // phone, USB reset, or an hdc server restart. hdc keeps reporting
        // `Connected` the whole time, so the presence check never fires — but
        // the session's loopback port is dead and its socket saw no RST, so
        // the stream looks healthy and never recovers. The port change is the
        // only signal available; treat it as a replug.
        for device in devices where device.ready {
            guard let port = device.localPort else { continue }
            if let previous = hdcPorts[device.serial], previous != port,
               let session = sessions.first(where: { $0.hdcSerial == device.serial }) {
                Log.info("hdc forward moved tcp:\(previous) -> tcp:\(port) — ending session \(session.id)")
                end(session)
            }
            hdcPorts[device.serial] = port
        }
        // Drop bookkeeping for devices that are gone, so a re-attach starts clean.
        let present = Set(devices.map(\.serial))
        hdcPorts = hdcPorts.filter { present.contains($0.key) }
        hdcDevices = devices
        hdcAvailable = available
        autoConnect()
    }

    private func autoConnect() {
        guard autoConnectEnabled else { return }
        dedupeSessions()
        // The -host/-port escape hatch is an explicit choice — dial it like
        // the wired devices (it joins them, not replaces them).
        if UserDefaults.standard.object(forKey: "host") != nil,
           !usbDisabled.contains("usb:first"), session(for: "usb:first") == nil {
            connect(to: .usb(udid: nil))
        }
        for device in usbDevices {
            // Not even a cable upgrade: the dial would reopen the app.
            guard !receiverClosedOnCable.contains(device.udid) else { continue }
            if let covering = activeSession(coveringUSB: device) {
                // usbDisabled gates auto-connecting a device, not the
                // transport of a session the user deliberately has running —
                // however it was started, the cable is better: take it.
                upgradeToUSB(covering, device: device)
            } else if !usbDisabled.contains("usb:\(device.udid)"), connectsOnAttach(device) {
                connect(to: .usb(udid: device.udid))
            }
        }
        // HarmonyOS devices: hdc's forward is ready as soon as the target
        // reports Connected, so attach means connect (same opt-out rule).
        // Every skip is logged: "nothing happened" was previously
        // indistinguishable from "polled and declined", which is exactly the
        // state that left a ready device waiting for a click.
        for device in hdcDevices where device.ready {
            let id = "hdc:\(device.serial)"
            // Log a skip when the reason changes, not on every 2 s poll.
            func note(_ reason: String) {
                guard hdcSkipNote[id] != reason else { return }
                hdcSkipNote[id] = reason
                Log.info("hdc \(device.serial): not auto-connecting — \(reason)")
            }
            if hdcOptOut.contains(id) {
                note("you disconnected it this session")
                continue
            }
            if let covering = activeSession(coveringHDC: device) {
                // The same device is streaming over WiFi and the cable is
                // back. Move it onto the wire without touching the display —
                // the same rule usbmuxd devices get from `upgradeToUSB`, so
                // plugging in always wins over WiFi, on both platforms.
                if !covering.onHDC, !covering.onUSB {
                    upgradeToHDC(covering, device: device)
                    continue
                }
                note("session \(covering.id) already covers it (deviceID \(covering.deviceID ?? "nil"), "
                     + "failed=\(covering.failed), live=\(covering.phase.isLive))")
                continue
            }
            guard let localPort = device.localPort else { continue }
            hdcSkipNote[id] = nil
            connect(to: .hdc(serial: device.serial, localPort: localPort))
        }
        // A device this Mac has streamed with before reconnects on sight —
        // no launch window, no click. That is what makes a headless Mac work:
        // it boots first, the phone is switched on minutes later, and the
        // session comes up by itself. Identity is the install id, so a rename
        // neither hides the device nor lets a stranger's phone in.
        for result in discovered {
            let target = ConnectionTarget.wifi(result)
            let service = serviceName(of: result) ?? target.sessionID
            // Log a skip when the reason changes, like the hdc loop: a device
            // that sits there unconnected with nothing in the log is the state
            // this whole section exists to make impossible.
            func skip(_ reason: String) {
                guard wifiSkipNote[service] != reason else { return }
                wifiSkipNote[service] = reason
                Log.info("WiFi \(service): not auto-connecting — \(reason)")
            }
            guard activeSession(coveringWiFi: result) == nil else {
                skip("a live session already serves it")
                continue
            }
            guard isKnownDevice(result) else {
                skip("no history with this receiver")
                continue
            }
            guard !cabled(result) else {
                skip("it is also on the cable, and the wired dial goes first")
                continue
            }
            wifiSkipNote[service] = nil
            connect(to: target)
        }
    }

    /// A receiver this Mac has a history with: it streamed here before
    /// (`wifiRemembered`), or its install id is one of the phones we have
    /// streamed with over a cable. Explicit disconnects are excluded, so the
    /// only way back in is the user asking again.
    private func isKnownDevice(_ result: NWBrowser.Result) -> Bool {
        let advertised = txtID(of: result)
        if let advertised, wifiOptOut.contains(advertised) { return false }
        // The remembered set is written under the canonical key, but an entry
        // from before the key existed is still under the service name — honour
        // both rather than making the user reconnect once to migrate.
        if wifiRemembered.contains(ConnectionTarget.wifi(result).sessionID) { return true }
        guard let advertised else { return false }
        if wifiRemembered.contains(DeviceKey.install(advertised)) { return true }
        return installIDByUDID.values.contains(advertised)
            || installIDByHDCSerial.values.contains(advertised)
    }

    /// An attached, auto-connectable USB device is (about to be) dialed over
    /// the cable — its WiFi service must not be grabbed in the launch race.
    ///
    /// "Attached" has to mean *usable*: hdc keeps listing a serial whose cable
    /// was pulled, as `Offline` with no forward. Counting that as cabled made
    /// the app skip the WiFi dial and then decline the hdc dial for the same
    /// device — a device visible on both transports and connected on neither.
    private func cabled(_ result: NWBrowser.Result) -> Bool {
        usbDevices.contains {
            sameDevice(result, $0) && !usbDisabled.contains("usb:\($0.udid)") && connectsOnAttach($0)
        } || hdcDevices.contains {
            Hdc.cableOwnsDial(ready: $0.ready, hasForward: $0.localPort != nil,
                              optedOut: hdcOptOut.contains("hdc:\($0.serial)"))
                && sameDevice(result, $0)
        }
    }

    /// Dialing an Android device in accessory mode switches its USB mode and
    /// opens the receiver app on it, so plugging in only connects a device
    /// that streamed over the cable before (its install id is known).
    /// Anything else is any Android phone plugged in to charge: the first
    /// connect is a click in the device list.
    private func connectsOnAttach(_ device: UsbmuxDevice) -> Bool {
        guard AOA.serial(fromUDID: device.udid) != nil else { return true }
        return !receiverClosedOnCable.contains(device.udid) && installIDByUDID[device.udid] != nil
    }

    /// A Mac receiver just appeared on the direct cable: connect to it unless
    /// a session already covers it (a live WiFi session moves onto the cable
    /// through the sender's own upgrade probe instead).
    private func connectNewlyCabled() {
        let nowOnCable = Set(discovered.compactMap { result in
            result.interfaces.contains(where: DirectCable.isDirectLink) ? serviceName(of: result) : nil
        })
        let plugged = nowOnCable.subtracting(onDirectCable)
        onDirectCable = nowOnCable
        everOnCable.formUnion(nowOnCable)
        guard autoConnectEnabled, !plugged.isEmpty else { return }
        for result in discovered {
            guard let name = serviceName(of: result), plugged.contains(name),
                  !cableOptOut.contains(name),
                  activeSession(coveringWiFi: result) == nil,
                  !alreadyServedOnCable(result),
                  // A USB-attached phone belongs to the usbmux path and its
                  // own opt-out, never this one.
                  !usbDevices.contains(where: { sameDevice(result, $0) }) else { continue }
            Log.info("\(name) appeared on the direct cable — connecting")
            connect(to: .wifi(result))
        }
    }

    /// A live session may already talk to this receiver under another
    /// service name (renamed while streaming). Match the install id when the
    /// browse result carries TXT; it often does not, so also treat any live
    /// session already on the cable as covering it: a second cabled Mac
    /// receiver at the same time is rare, and a click still connects it.
    private func alreadyServedOnCable(_ result: NWBrowser.Result) -> Bool {
        let id = txtID(of: result)
        return sessions.contains { s in
            guard !s.failed else { return false }
            if let id, s.deviceID == id { return true }
            return s.wired && s.deviceKind == "Mac"
        }
    }

    private func wiredDevicesChanged() {
        let devices = usbmuxDevices + accessoryDevices
        let detached = Set(usbDevices.map(\.udid)).subtracting(devices.map(\.udid))
        usbDevices = devices
        receiverClosedOnCable.subtract(detached)
        failover(detachedUDIDs: detached)
        autoConnect()
    }

    /// How to dial a cabled device: usbmuxd, or accessory mode for Android.
    private func wiredTransport(udid: String?, port: UInt16) -> SenderTransport {
        if let serial = udid.flatMap(AOA.serial(fromUDID:)) {
            return .accessory(serial: serial)
        }
        return .usb(udid: udid, port: port)
    }

    /// Cable plugged in while the device streams over WiFi: migrate the live
    /// session onto USB. No-op when the session is already cabled.
    private func upgradeToUSB(_ session: DeviceSession, device: UsbmuxDevice) {
        guard !session.onUSB, let portNum = UInt16(port) else { return }
        Log.info("cable attached for \(session.id) — migrating to USB")
        session.onUSB = true
        session.usbUDID = device.udid
        // The match may have been by name only — pin the strong identity so
        // future matching (and the next launch) recognizes the pair.
        if let id = session.deviceID { installIDByUDID[device.udid] = id }
        session.sender.switchTransport(to: wiredTransport(udid: device.udid, port: portNum))
    }

    /// Cable unplugged under a live session: fail over to the device's WiFi
    /// service if one is visible. Without one the session keeps its normal
    /// fate — retry over USB through the grace period, then end.
    private func failover(detachedUDIDs: Set<String>) {
        guard autoConnectEnabled, !detachedUDIDs.isEmpty else { return }
        for session in sessions where session.onUSB {
            guard let udid = session.usbUDID, detachedUDIDs.contains(udid),
                  let result = wifiService(for: session) else { continue }
            Log.info("cable detached for \(session.id) — failing over to WiFi")
            session.onUSB = false
            session.wifiServiceName = serviceName(of: result)
            session.sender.switchTransport(to: .tcp(result.endpoint))
        }
    }

    /// The same move for an hdc device, which has no detach callback: the
    /// polling watcher notices the serial leaving the ready set and this runs
    /// on the first missed poll.
    ///
    /// `switchTransport` swaps only the socket — the virtual display, its
    /// saved position and the capture pipeline all stay, so the user sees the
    /// screen keep its place instead of a new monitor appearing. Identity is
    /// the install id: the WiFi service is picked by `wifiService(for:)`, never
    /// by the name the phone happens to be called today.
    ///
    /// Returns false when there is nothing to move to (WiFi off, receiver
    /// gone), leaving the session on hdc so the caller's grace path can end it
    /// like any other departure.
    @discardableResult
    private func failoverToWiFi(_ session: DeviceSession) -> Bool {
        guard autoConnectEnabled, session.onHDC, !session.failed,
              let result = wifiService(for: session) else { return false }
        Log.info("hdc \(session.hdcSerial ?? "?") left the wire for \(session.id) — failing over to WiFi")
        session.onHDC = false
        session.wifiServiceName = serviceName(of: result)
        session.sender.switchTransport(to: .tcp(result.endpoint))
        return true
    }

    /// WiFi going, cable back: move the live session onto hdc's forward so the
    /// wired path wins again, exactly as `upgradeToUSB` does for usbmuxd.
    private func upgradeToHDC(_ session: DeviceSession, device: HdcDevice) {
        guard !session.onHDC, let localPort = device.localPort else { return }
        Log.info("hdc \(device.serial) back on the wire for \(session.id) — migrating to hdc")
        session.onHDC = true
        session.onUSB = false
        session.homeHDCSerial = device.serial
        // Pin the identity so the next launch recognizes the pair without
        // waiting for a hello.
        if let id = session.deviceID { installIDByHDCSerial[device.serial] = id }
        session.sender.switchTransport(to: .tcp(.hostPort(
            host: "127.0.0.1", port: NWEndpoint.Port(rawValue: localPort)!)))
    }

    /// A quit receiver app loses its Bonjour advertisement within ~1s, far
    /// faster than WiFi dial timeouts can notice (dials to a withdrawn
    /// service stall rather than getting refused). Report the withdrawal to
    /// each live WiFi session's sender; it only acts if its connection is
    /// already down too, which together proves the app is gone. Debounced
    /// 3s: an mDNS record can drop briefly during a WiFi roam — only a
    /// withdrawal that persists counts. One-shot, guarded re-check, so
    /// overlapping browse events at worst repeat an idempotent call.
    private func endSessionsWhoseServiceVanished() {
        for session in sessions where !session.onUSB {
            guard wifiService(for: session) == nil else { continue }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self, weak session] in
                guard let self, let session,
                      self.sessions.contains(where: { $0 === session }),
                      self.wifiService(for: session) == nil else { return }
                session.sender.peerServiceWithdrawn()
            }
        }
    }

    /// The discovered WiFi service belonging to this session's device.
    private func wifiService(for session: DeviceSession) -> NWBrowser.Result? {
        discovered.first { result in
            if let id = txtID(of: result), let deviceID = session.deviceID {
                return id == deviceID
            }
            let name = serviceName(of: result)
            return name != nil && (name == session.wifiServiceName || name == session.name)
        }
    }

    /// Safety net, not a feature: if identity was learned too late (old
    /// receiver, renamed service) and one physical device ended up with two
    /// sessions, the transports steal the receiver's single connection from
    /// each other forever. Keep the cable, drop the WiFi twin.
    private func dedupeSessions() {
        // Keys are canonical now (`d:<installID>`), so two live sessions for
        // one device can only survive in the narrow window where a dial made
        // under a placeholder key is still running when a handshake names the
        // hardware. Collapse them there, and keep the wired one: the cable is
        // the better link and it is what the user physically just did.
        var kept: [String: DeviceSession] = [:]
        for s in sessions where !s.failed {
            guard let other = kept[s.key] else { kept[s.key] = s; continue }
            let wired: (DeviceSession) -> Bool = { $0.onUSB || $0.onHDC }
            let (keep, drop) = wired(s) && !wired(other) ? (s, other) : (other, s)
            kept[s.key] = keep
            Log.info("two sessions for one device (key \(s.key)) — keeping \(keep.id), dropping \(drop.id)")
            end(drop)
        }
    }

    /// Human-readable device name for a target (no transport suffix — the
    /// UI shows transports separately).
    func label(for target: ConnectionTarget) -> String {
        switch target {
        case .usb(let udid):
            if let device = usbDevices.first(where: { $0.udid == udid }), let name = device.name {
                return name
            }
            if udid == nil { return "Manual (\(host):\(port))" }
            return udid.flatMap(AOA.serial(fromUDID:)) == nil ? "iPhone / iPad" : "Android device"
        case .hdc(let serial, _):
            // Prefer the name the receiver last announced: it is the only one
            // the user chose. The model is a fallback, the transport a last
            // resort — the serial is an identity, not a label.
            if let last = lastNameByHDCSerial[serial], !last.isEmpty { return last }
            if let device = hdcDevices.first(where: { $0.serial == serial }) { return device.name }
            return "HarmonyOS device"
        case .wifi(let result):
            return serviceName(of: result) ?? "WiFi device"
        }
    }

    /// The one identity this target has, whichever port it came in on.
    ///
    /// Only the install id is known to every transport: the Bonjour TXT record
    /// carries it, and hdc/USB learn it on their first handshake and cache it
    /// per serial/udid. So wherever it is already known — a remembered phone,
    /// or any WiFi record — the session is keyed by it from the start, and
    /// `hdc:` / `wifi:` remain only as placeholders for a first-ever dial.
    private func deviceKey(for target: ConnectionTarget) -> String {
        switch target {
        case .usb(let udid):
            if let udid, DeviceKey.usable(installIDByUDID[udid]) {
                return DeviceKey.install(installIDByUDID[udid]!)
            }
        case .hdc(let serial, _):
            if DeviceKey.usable(installIDByHDCSerial[serial]) {
                return DeviceKey.install(installIDByHDCSerial[serial]!)
            }
        case .wifi(let result):
            if DeviceKey.usable(txtID(of: result)) { return DeviceKey.install(txtID(of: result)!) }
        }
        return target.sessionID
    }

    /// Promote a placeholder key to the canonical one as soon as a handshake
    /// names the device. Nothing else about the session changes: the display,
    /// the socket and the row stay where they are — only the string that
    /// identifies them stops depending on the cable.
    private func adoptDeviceKey(_ session: DeviceSession, installID: String?) {
        let taken = Set(sessions.filter { $0 !== session }.map(\.key))
        guard let canonical = DeviceKey.adopted(current: session.key, installID: installID,
                                                takenKeys: taken) else { return }
        Log.info("session \(session.id) — device key \(session.key) → \(canonical)")
        // Remember the device under its canonical key as well. The placeholder
        // entry is kept on purpose: a Bonjour record that arrives without its
        // TXT record has no install id to look up, and the service name is
        // then the only thing left to recognise it by.
        wifiRemembered.insert(canonical)
        session.adoptKey(canonical)
    }

    func session(for id: String) -> DeviceSession? {
        sessions.first { $0.key == id || $0.id == id }
    }

    /// The session serving this target, however that device is attached.
    /// Canonical key first, then the key the session was created under, then
    /// the device-level covering checks, so a phone that moved between cable
    /// and WiFi is still found by its new port.
    func session(for target: ConnectionTarget) -> DeviceSession? {
        // Resolving the keys through a `[String]` is deliberate. When these
        // two lookups were written as calls, the fallback said
        // `session(for: target)` — which is this overload — so the first time
        // the canonical key missed the method called itself until the stack
        // guard faulted (crash: EXC_BAD_ACCESS / Stack Guard, `session(for:)`
        // 60 frames deep). "The user just disconnected a device whose Bonjour
        // record is still on the air" is exactly that miss.
        for key in Self.sessionKeyCandidates(canonical: deviceKey(for: target),
                                             transport: target.sessionID) {
            if let s = session(for: key) { return s }
        }
        switch target {
        case .usb(let udid?):
            return usbDevices.first { $0.udid == udid }.flatMap { activeSession(coveringUSB: $0) }
        case .hdc(let serial, _):
            return hdcDevices.first { $0.serial == serial }.flatMap { activeSession(coveringHDC: $0) }
        case .wifi(let result):
            return activeSession(coveringWiFi: result)
        default:
            return nil
        }
    }

    /// Keys to look a session up by, most specific first, deduplicated.
    ///
    /// `canonical` is the install-id key once a handshake has named the device;
    /// `transport` is the key the session was created with before that (a
    /// session that predates the naming still answers to it through `id`).
    nonisolated static func sessionKeyCandidates(canonical: String,
                                                 transport: String) -> [String] {
        canonical == transport ? [canonical] : [canonical, transport]
    }

    /// Derive a stable, per-device display serial from the session identity.
    /// FNV-1a over the id string; macOS keys saved display arrangement on
    /// vendor/product/serial, so each device keeps its screen position.
    private static func displaySerial(for id: String) -> UInt32 {
        var hash: UInt32 = 2_166_136_261
        for byte in id.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        return hash == 0 ? 1 : hash
    }

    /// The key macOS remembers this device's screen position under.
    ///
    /// It names the *device*, not the transport, because a session can move
    /// between hdc and WiFi while keeping its virtual display: if the key
    /// followed the transport, the panel would come back as a new monitor and
    /// land somewhere else in the arrangement. See `Hdc.displayIdentityKey`.
    private func identityKey(for target: ConnectionTarget) -> String {
        switch target {
        case .hdc(let serial, _):
            return Hdc.displayIdentityKey(serial: serial, advertisedID: nil, serviceName: nil,
                                          installIDBySerial: installIDByHDCSerial)
        case .usb(let udid):
            return "usb:\(udid ?? "first")"
        case .wifi(let result):
            return Hdc.displayIdentityKey(serial: nil, advertisedID: txtID(of: result),
                                          serviceName: serviceName(of: result),
                                          installIDBySerial: installIDByHDCSerial)
        }
    }

    // A display identity macOS saved hostile state for (see
    // MacSender.setupExtend) is abandoned permanently: the validated offset
    // from the device's base identity is persisted per session id and every
    // future session starts from it.
    private static func identityOffsetKey(for id: String) -> String { "displaySerialBump.\(id)" }
    private func identityOffset(for id: String) -> UInt32 {
        UInt32(clamping: UserDefaults.standard.integer(forKey: Self.identityOffsetKey(for: id)))
    }

    func connect(to target: ConnectionTarget, userInitiated: Bool = false,
                 awaitingWake: Bool = false) {
        let id = deviceKey(for: target)
        let transportKey = target.sessionID
        if let existing = session(for: id) {
            // A failed session holds no pipeline — replace the corpse
            // instead of letting it swallow the fresh attempt.
            guard existing.failed else { return }
            end(existing)
        }

        // Never create a second session for the same physical device — the
        // receiver holds one connection, so a twin would steal it. But an
        // explicit user click overrides: e.g. right after unplugging the
        // cable, the dying USB session sits in its 10s reconnect grace and
        // would otherwise swallow the tap on the WiFi row.
        let covering: DeviceSession?
        switch target {
        case .usb(let udid?):
            covering = usbDevices.first(where: { $0.udid == udid })
                .flatMap { activeSession(coveringUSB: $0) }
        case .hdc(let serial, _):
            covering = hdcDevices.first(where: { $0.serial == serial })
                .flatMap { activeSession(coveringHDC: $0) }
        case .wifi(let result):
            covering = activeSession(coveringWiFi: result)
        default:
            covering = nil
        }
        if let covering {
            guard userInitiated else { return }
            Log.info("user chose \(id) — taking over from \(covering.id)")
            end(covering)
        }

        // Connecting a device clears its "don't auto-connect" state. The
        // transport sets stay keyed by transport (that is the question they
        // answer); the device-scoped ones — remembered, opted out — use the
        // canonical key, so clearing works no matter how it arrives.
        switch target {
        case .usb(let udid):
            usbDisabled.remove(transportKey)
            if userInitiated, let udid { receiverClosedOnCable.remove(udid) }
        case .hdc:
            hdcOptOut.remove(transportKey)
        case .wifi(let result):
            wifiRemembered.remove(transportKey)
            wifiRemembered.insert(id)
            if userInitiated, let name = serviceName(of: result) { cableOptOut.remove(name) }
        }
        // A click is the user changing their mind about a device they turned
        // off earlier; an automatic connection is only reached for a device
        // that never opted out. Either way the id, once known, is the key.
        if userInitiated, let installID = DeviceKey.installID(in: id) {
            wifiOptOut.remove(installID)
        }

        let transport: SenderTransport
        switch target {
        case .usb(let udid):
            guard let portNum = UInt16(port) else { return }
            if UserDefaults.standard.object(forKey: "host") != nil, udid == nil {
                // Manual override: dial a plain TCP endpoint instead of usbmuxd.
                transport = .tcp(.hostPort(host: NWEndpoint.Host(host),
                                           port: NWEndpoint.Port(rawValue: portNum)!))
            } else {
                transport = wiredTransport(udid: udid, port: portNum)
            }
        case .hdc(_, let localPort):
            // hdc already forwarded the device's :9000 onto this loopback
            // port; the sender just dials it like any other TCP endpoint.
            transport = .tcp(.hostPort(host: "127.0.0.1",
                                       port: NWEndpoint.Port(rawValue: localPort)!))
        case .wifi(let result):
            transport = .tcp(result.endpoint)
        }

        let name = label(for: target)
        // The display's identity outlives this transport: a phone that arrives
        // over WiFi keeps the key its cable sessions used (see identityKey).
        let identity = identityKey(for: target)
        Log.info("session \(id) — display identity \(identity)")
        let sender = MacSender(transport: transport, name: name, mode: mode,
                               quality: quality, displaySerial: Self.displaySerial(for: identity),
                               identityOffset: identityOffset(for: identity),
                               awaitingWake: awaitingWake)
        let session = DeviceSession(id: id, target: target, name: name, sender: sender,
                                    displayIdentity: identity)
        if case .wifi(let result) = target {
            session.wifiServiceName = serviceName(of: result)
        }
        sender.onStatus = { [weak session] text, phase in
            // Retry loops re-announce the same status every second (e.g. the
            // asleep wait) — only a change is worth the UI churn and the log line.
            guard let session, session.status != text else {
                // The text can repeat while the meaning advances (a retry that
                // finally connects) — keep the dot honest either way.
                session?.phase = phase
                return
            }
            session.status = text
            session.phase = phase
            Log.info("status[\(id)]: \(text)")
        }
        sender.onHello = { [weak self, weak session] info in
            guard let self, let session else { return }
            session.deviceID = info.id
            session.deviceKind = info.device
            session.helloArrived(info)
            let power = (info.power ?? []).compactMap(PowerAction.init(rawValue:))
            if power != session.powerActions {
                Log.info("session \(session.id) power actions: "
                    + (power.isEmpty ? "none" : power.map(\.rawValue).joined(separator: ",")))
                session.powerActions = power
            }
            if case .usb(let udid?) = session.target, let installID = info.id {
                self.installIDByUDID[udid] = installID
            }
            if case .hdc(let serial, _) = session.target {
                if let installID = info.id { self.installIDByHDCSerial[serial] = installID }
                // Remember what the receiver calls itself. hdc cannot be asked
                // for a name, so this cache is the only thing that keeps the
                // row labelled after the user renames it on the phone and
                // before the next successful handshake.
                if let name = info.device, !name.isEmpty,
                   self.lastNameByHDCSerial[serial] != name {
                    self.lastNameByHDCSerial[serial] = name
                    Log.info("hdc \(serial) calls itself \"\(name)\"")
                }
            }
            self.dedupeSessions()
            // The receiver just named itself — if this session was still on a
            // transport placeholder, take the device's canonical key now.
            self.adoptDeviceKey(session, installID: info.id)
            // The learned identity may reveal that this WiFi session's device
            // is cabled — take the upgrade opportunity right away.
            self.autoConnect()
        }
        sender.onStats = { [weak session] frames, _ in
            session?.framesSent = frames
        }
        sender.onDisconnected = { [weak self, weak session] in
            // Device unplugged / left the network and stayed gone: end this
            // session fully (virtual display + capture + indicator). No
            // transport fallback — reconnecting is the user's call.
            guard let self, let session else { return }
            Log.info("device disconnected — session \(session.id) stopped")
            self.end(session)
        }
        sender.onPeerSleeping = { [weak self, weak session] in
            // The device locked. Unlike a plain disconnect this is a
            // known-temporary state announced by the receiver, so ending
            // the session (which frees the cursor from the now-invisible
            // display) is paired with a replacement session that dials
            // patiently until the device wakes and accepts again.
            guard let self, let session else { return }
            let target = session.target
            Log.info("session \(session.id) asleep — display down, waiting for wake")
            self.end(session)
            self.connect(to: target, awaitingWake: true)
        }
        sender.onCaptureStoppedByUser = { [weak self, weak session] in
            // The user stopped the capture in the system UI — same intent as
            // the in-app Disconnect, so it also opts the device out of
            // auto-connect (or the next browse event would resurrect it).
            guard let self, let session else { return }
            Log.info("session \(session.id) capture stopped via the system UI — honoring as disconnect")
            self.disconnect(session)
        }
        sender.onDisplayIdentityBumped = { [weak session] totalOffset in
            // The sender reports the validated absolute offset — store it
            // as-is. Adding would double-count when a rotation rebuild
            // re-discovers the same poisoned identity within one session.
            guard let session else { return }
            // Written under the identity the sender was built with, which is
            // the same string `connect` read the offset from — recomputing it
            // from `target` could name a different key after a migration and
            // save the bump where the next session will not look for it.
            UserDefaults.standard.set(Int(totalOffset),
                                      forKey: Self.identityOffsetKey(for: session.displayIdentity))
            Log.info("display identity for \(session.id) moved to offset \(totalOffset) — "
                + "macOS saved hostile state for the old one")
        }
        sender.onTransportPath = { [weak session] wired in
            session?.wired = wired
        }
        sender.onPeerClosed = { [weak self, weak session] in
            // The receiver app quit — a deliberate goodbye, so no reconnect
            // waits around. Reopening the app is a fresh start handled by
            // the normal discovery/auto-connect paths.
            guard let self, let session else { return }
            Log.info("session \(session.id) closed by the receiver — ending")
            if session.onUSB, let udid = session.usbUDID, AOA.serial(fromUDID: udid) != nil {
                self.receiverClosedOnCable.insert(udid)
            }
            self.end(session)
        }
        sessions.append(session)
        Task {
            do {
                try await sender.start()
            } catch is CancellationError {
                // stopped by the user while waiting — nothing to report
            } catch {
                Log.info("sender failed to start: \(error)")
                session.status = String(format: String(localized: "Failed: %@"),
                                        error.localizedDescription)
                session.phase = .failed
                // Free the half-built pipeline: a leaked virtual display
                // would keep holding this device's serial, and a parked
                // live-looking session would swallow every future connect.
                session.failed = true
                sender.stop()
            }
        }
    }

    /// User-initiated disconnect: also opt the device out of auto-connect.
    func disconnect(_ session: DeviceSession) {
        // One record covers every transport this device can use. The install
        // id survives a rename and a cable swap, so a phone disconnected over
        // the wire cannot come straight back over WiFi — which is exactly what
        // the on-sight rule would otherwise do.
        if let advertised = session.deviceID ?? DeviceKey.installID(in: session.key) {
            wifiOptOut.insert(advertised)
        }
        switch session.target {
        case .usb: usbDisabled.insert(session.transportKey)
        // hdc opts out in memory only: a headless Mac cannot click the device
        // back on, so persisting this would keep it dark after a restart.
        case .hdc: hdcOptOut.insert(session.transportKey)
        case .wifi:
            wifiRemembered.remove(session.key)
            if let name = session.wifiServiceName, everOnCable.contains(name) {
                cableOptOut.insert(name)
            }
        }
        // A session that moved onto hdc from WiFi keeps its WiFi target, so
        // the cable side needs its own record.
        if let serial = session.hdcSerial, session.onHDC {
            hdcOptOut.insert("hdc:\(serial)")
        }
        // A migrated session is also reachable the other way — opt that side
        // out too, or auto-connect resurrects the device moments later.
        if session.onUSB, let udid = session.usbUDID { usbDisabled.insert("usb:\(udid)") }
        if let name = session.wifiServiceName { wifiRemembered.remove("wifi:\(name)") }
        end(session)
    }

    func disconnectAll() {
        sessions.forEach { disconnect($0) }
    }

    /// Restart a session that failed to start (its pipeline is already
    /// freed): tear the corpse out and dial the same target fresh. The
    /// socket-only Reconnect can't help there — nothing was ever built.
    func retry(_ session: DeviceSession) {
        let target = session.target
        end(session)
        connect(to: target, userInitiated: true)
    }

    private func end(_ session: DeviceSession) {
        session.sender.stop()
        sessions.removeAll { $0 === session }
    }

    /// Mode/quality apply per-pipeline at construction — rebuild every session.
    func restartAll() {
        guard running else { return }
        let targets = sessions.map(\.target)
        sessions.forEach { $0.sender.stop() }
        sessions.removeAll()
        targets.forEach { connect(to: $0) }
        autoConnect()   // a rebuilt WiFi session may deserve its cable back
    }

    // MARK: - Device list (one row per physical device)

    struct DeviceEntry: Identifiable {
        let id: String
        let name: String
        let usbTarget: ConnectionTarget?
        let hdcTarget: ConnectionTarget?
        let wifiTarget: ConnectionTarget?

        var transportLabel: String {
            var transports: [String] = []
            if usbTarget != nil { transports.append("USB") }
            if hdcTarget != nil { transports.append("HDC") }
            if wifiTarget != nil { transports.append("WiFi") }
            return transports.joined(separator: " · ")
        }
        /// Lowest latency first.
        var preferredTarget: ConnectionTarget? { usbTarget ?? hdcTarget ?? wifiTarget }
    }

    var deviceEntries: [DeviceEntry] {
        var entries: [DeviceEntry] = []
        var mergedServices = Set<String>()
        var coveredSessionIDs = Set<String>()

        for device in usbDevices {
            // A discovered WiFi service for the same hardware folds into
            // this row instead of appearing as a second device.
            let twin = discovered.first { sameDevice($0, device) }
            if let twin, let name = serviceName(of: twin) { mergedServices.insert(name) }
            let usbTarget = ConnectionTarget.usb(udid: device.udid)
            coveredSessionIDs.insert(usbTarget.sessionID)
            if let twin { coveredSessionIDs.insert(ConnectionTarget.wifi(twin).sessionID) }
            // A WiFi-identity session migrated onto this cable serves the
            // device even when its service is no longer advertised.
            if let covering = activeSession(coveringUSB: device) {
                coveredSessionIDs.insert(covering.id)
            }
            entries.append(DeviceEntry(
                id: "device:\(device.udid)",
                name: device.name
                    ?? twin.flatMap(serviceName)
                    ?? session(for: usbTarget)?.deviceKind
                    ?? label(for: usbTarget),
                usbTarget: usbTarget,
                hdcTarget: nil,
                wifiTarget: twin.map { .wifi($0) }))
        }
        // HarmonyOS devices over hdc. A discovered WiFi service for the same
        // hardware folds into this row, exactly like the USB rows above.
        for device in hdcDevices {
            let twin = discovered.first { sameDevice($0, device) }
            if let twin, let name = serviceName(of: twin) { mergedServices.insert(name) }
            let hdcTarget = device.localPort.map {
                ConnectionTarget.hdc(serial: device.serial, localPort: $0)
            }
            if let hdcTarget { coveredSessionIDs.insert(hdcTarget.sessionID) }
            if let twin { coveredSessionIDs.insert(ConnectionTarget.wifi(twin).sessionID) }
            if let covering = activeSession(coveringHDC: device) {
                coveredSessionIDs.insert(covering.id)
            }
            entries.append(DeviceEntry(
                id: "device:hdc:\(device.serial)",
                name: Hdc.displayName(
                    serviceName: twin.flatMap(serviceName),
                    liveKind: hdcTarget.flatMap { session(for: $0)?.deviceKind },
                    lastName: lastNameByHDCSerial[device.serial],
                    productName: device.name,
                    serial: device.serial),
                usbTarget: nil,
                hdcTarget: hdcTarget,
                wifiTarget: twin.map { .wifi($0) }))
        }
        if UserDefaults.standard.object(forKey: "host") != nil {
            let target = ConnectionTarget.usb(udid: nil)
            coveredSessionIDs.insert(target.sessionID)
            entries.append(DeviceEntry(id: target.sessionID, name: label(for: target),
                                       usbTarget: target, hdcTarget: nil, wifiTarget: nil))
        }
        for result in discovered {
            guard let name = serviceName(of: result), !mergedServices.contains(name)
            else { continue }
            let target = ConnectionTarget.wifi(result)
            coveredSessionIDs.insert(target.sessionID)
            // A USB-identity session that failed over to WiFi serves this
            // service — claim it, or it would dangle as a second row and
            // this one would offer a Connect that steals the receiver.
            if let covering = activeSession(coveringWiFi: result) {
                coveredSessionIDs.insert(covering.id)
            }
            entries.append(DeviceEntry(id: "service:\(name)", name: name,
                                       usbTarget: nil, hdcTarget: nil, wifiTarget: target))
        }
        // Sessions whose device vanished from discovery (e.g. Bonjour record
        // gone while the stream is still alive) keep a row to disconnect.
        for session in sessions where !coveredSessionIDs.contains(session.id) {
            entries.append(DeviceEntry(id: session.id, name: session.name,
                                       usbTarget: nil, hdcTarget: nil, wifiTarget: nil))
        }
        return entries
    }

    func session(for entry: DeviceEntry) -> DeviceSession? {
        if let target = entry.usbTarget {
            if let s = session(for: target) { return s }
            if case .usb(let udid?) = target,
               let device = usbDevices.first(where: { $0.udid == udid }),
               let s = activeSession(coveringUSB: device) { return s }
        }
        if let target = entry.hdcTarget {
            if let s = session(for: target) { return s }
            if case .hdc(let serial, _) = target,
               let device = hdcDevices.first(where: { $0.serial == serial }),
               let s = activeSession(coveringHDC: device) { return s }
        }
        if let target = entry.wifiTarget {
            if let s = session(for: target) { return s }
            // Transport-migrated sessions keep their original identity — a
            // USB-identity session failed over to WiFi still owns this row.
            if case .wifi(let result) = target,
               let s = activeSession(coveringWiFi: result) { return s }
        }
        return session(for: entry.id)   // dangling-session rows
    }
}

/// Polls the permission states the app depends on so the UI can surface
/// exactly what's missing instead of failing silently.
@MainActor
final class PermissionMonitor: ObservableObject {
    @Published var screenRecording = false
    @Published var accessibility = false
    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { _ in
            Task { @MainActor in self.refresh() }
        }
    }

    func refresh() {
        screenRecording = CGPreflightScreenCaptureAccess()
        accessibility = AXIsProcessTrusted()
    }

    /// Fire the system permission dialog on demand. macOS only shows each
    /// dialog once per reset — after that the call just (re)registers the
    /// app in System Settings, so the row exists to toggle manually.
    func requestScreenRecording() {
        CGRequestScreenCaptureAccess()
        refresh()
    }

    func requestAccessibility() {
        _ = InputInjector.ensureAccessibilityPermission()
        refresh()
    }

    static func openPrivacyPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}

struct ContentView: View {
    @ObservedObject var controller: SenderController
    @StateObject private var permissions = PermissionMonitor()
    // Optional so the view still compiles/previews without an updater (e.g.
    // if Sparkle ever fails to start); the button just disables itself then.
    let updater: SPUStandardUpdaterController?

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("OpenDisplay")
                        .font(.title3.bold())
                    Text("Your iPads, iPhones and Macs as extra displays")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if controller.running {
                    Button("Disconnect All") { controller.disconnectAll() }
                        .controlSize(.large)
                }
            }
            .padding(16)

            Divider()

            // Settings
            Form {
                Section("Devices") {
                    if controller.deviceEntries.isEmpty {
                        Text("No devices found — plug one in via USB, or open the OpenDisplay app on a device on this WiFi network.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !controller.hdcAvailable {
                        Text("HarmonyOS USB needs hdc from the DevEco Studio SDK. Install DevEco Studio (or put hdc on PATH); OpenDisplay finds it automatically.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(controller.deviceEntries) { entry in
                        if let session = controller.session(for: entry) {
                            // Title from the entry, not the session: the
                            // session name was snapshotted at connect time,
                            // often before lockdown resolved the real name.
                            SessionRow(title: entry.name, session: session,
                                       controller: controller)
                        } else {
                            HStack(alignment: .firstTextBaseline) {
                                Circle()
                                    .fill(.secondary.opacity(0.5))
                                    .frame(width: 9, height: 9)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                    Text(entry.transportLabel)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if let target = entry.preferredTarget {
                                    Button("Connect") {
                                        controller.connect(to: target, userInitiated: true)
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }

                Picker("Mode", selection: $controller.mode) {
                    Text("Extend").tag(CaptureMode.extend)
                    Text("Mirror").tag(CaptureMode.mirror)
                }
                .pickerStyle(.segmented)
                .onChange(of: controller.mode) { controller.restartAll() }

                VStack(alignment: .leading, spacing: 4) {
                    Picker("Quality", selection: $controller.quality) {
                        ForEach(StreamQuality.allCases, id: \.self) { q in
                            Text(q.label).tag(q)
                        }
                    }
                    .onChange(of: controller.quality) { controller.restartAll() }
                    Text(controller.quality.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Picker("Show app in", selection: $controller.presentation) {
                        ForEach(AppPresentation.allCases, id: \.self) { p in
                            Text(p.label).tag(p)
                        }
                    }
                    if controller.presentation == .background {
                        Text("No menu bar or Dock icon — streaming keeps running. Open the OpenDisplay app again (Spotlight/Finder) to show this window.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                LabeledContent("Display layout") {
                    Button("Arrange Displays…") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Displays-Settings.extension") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .controlSize(.small)
                }
                .help("Opens System Settings → Displays, where you can position the extended displays relative to your Mac screen (Arrange…). Each device shows up as its own display, named after the device.")

                Section("Permissions") {
                    permissionRow(
                        String(localized: "Screen Recording"),
                        granted: permissions.screenRecording,
                        help: String(localized: "Required to capture the display."),
                        anchor: "Privacy_ScreenCapture",
                        request: { permissions.requestScreenRecording() }
                    )
                    permissionRow(
                        String(localized: "Accessibility"),
                        granted: permissions.accessibility,
                        help: String(localized: "Required for touch input from the device, and to share this Mac's mouse and keyboard with a receiving Mac."),
                        anchor: "Privacy_Accessibility",
                        request: { permissions.requestAccessibility() }
                    )
                    // macOS offers no API to query Local Network access, so
                    // infer from discovery: a blocked browse is a definite no,
                    // an empty one may just mean no receiver is open.
                    permissionRow(
                        String(localized: "Local Network"),
                        granted: !controller.discovered.isEmpty,
                        uncertain: controller.discovered.isEmpty && !controller.localNetworkDenied,
                        help: controller.localNetworkDenied
                            ? String(localized: "Off for OpenDisplay on this Mac, so WiFi mode finds no devices. Allow OpenDisplay under Privacy & Security → Local Network.")
                            : String(localized: "Required for WiFi mode. If no device appears in the Devices list, allow OpenDisplay under Privacy & Security → Local Network on this Mac AND on the device — and keep the OpenDisplay app open there."),
                        anchor: "Privacy_LocalNetwork"
                    )
                }
            }
            .formStyle(.grouped)
            // Scrollable + fixed panel height: MenuBarExtra windows mis-measure
            // grouped Forms (clipping on small displays), so size explicitly
            // and let the form scroll when it doesn't fit.

            Divider()

            // Status bar
            HStack(spacing: 8) {
                Circle()
                    .fill(controller.running ? .green : .secondary.opacity(0.5))
                    .frame(width: 9, height: 9)
                Text(controller.running
                     ? (controller.sessions.count == 1
                        ? String(format: String(localized: "%lld device connected"),
                                 Int64(controller.sessions.count))
                        // Chinese, Japanese and Korean have no plural form:
                        // both keys carry the same translation there.
                        : String(format: String(localized: "%lld devices connected"),
                                 Int64(controller.sessions.count)))
                     : String(localized: "Idle"))
                    .font(.callout)
                    .lineLimit(1)
                Spacer()
                // Support affordance: bug reports are much easier to act on
                // with the log attached, and users shouldn't have to be told a
                // filesystem path to find it.
                Button("Logs") { Log.revealInFinder() }
                    .controlSize(.small)
                    .help("Reveal the OpenDisplay log files in Finder")
                if let updater {
                    CheckForUpdatesView(updater: updater)
                }
                Button("Quit") { NSApp.terminate(nil) }
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .frame(width: 440, height: 540)
    }

    @ViewBuilder
    private func permissionRow(_ title: String, granted: Bool, uncertain: Bool = false,
                               help: String, anchor: String,
                               request: (() -> Void)? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: uncertain ? "questionmark.circle.fill"
                            : granted ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(uncertain ? .orange : granted ? .green : .red)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if uncertain || !granted {
                    Text(help)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if uncertain || !granted {
                if let request {
                    Button("Grant…") { request() }
                        .controlSize(.small)
                        .help(String(format: String(localized: "Ask macOS for this permission. If the system dialog was already dismissed once, this registers the app under %@ in System Settings — flip the toggle there."),
                                     title))
                }
                Button("Open Settings") {
                    PermissionMonitor.openPrivacyPane(anchor)
                }
                .controlSize(.small)
            }
        }
    }
}

/// One connected device: live status, throughput, reconnect + disconnect.
@MainActor
struct SessionRow: View {
    let title: String
    @ObservedObject var session: DeviceSession
    let controller: SenderController
    @State private var confirmingShutdown = false
    @State private var choosingDisplaySize = false

    private var statusColor: Color {
        // From the phase, not the wording: matching "Extending"/"Connected"
        // on the status string worked only while the UI was English-only.
        if session.phase == .failed { return .red }
        return session.phase.isLive ? .green : .orange
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Circle()
                .fill(statusColor)
                .frame(width: 9, height: 9)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text("\(session.transportLabel) · \(session.status)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            // A live session recovers on its own (liveness watchdog, redial,
            // transport failover), so only a failed start gets a button.
            if session.failed {
                Button("Retry") { controller.retry(session) }
                    .controlSize(.small)
                    .help("Start this connection over")
            }
            if session.powerActions.contains(.shutdown) {
                Button {
                    confirmingShutdown = true
                } label: {
                    Image(systemName: "power")
                }
                .controlSize(.small)
                .help(String(format: String(localized: "Shut down %@"), title))
                .confirmationDialog(Text(String(format: String(localized: "Shut down %@ now?"), title)),
                                    isPresented: $confirmingShutdown) {
                    Button("Shut Down", role: .destructive) { session.sender.requestPower(.shutdown) }
                } message: {
                    Text("Apps on it with unsaved changes can still stop the shutdown.")
                }
            }
            if !session.displaySizeOutcomes.isEmpty {
                Button {
                    choosingDisplaySize = true
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .controlSize(.small)
                .help(String(format: String(localized: "Display size of %@"), title))
                .popover(isPresented: $choosingDisplaySize, arrowEdge: .bottom) {
                    DisplaySizePicker(session: session)
                }
            }
            Button("Disconnect") { controller.disconnect(session) }
                .controlSize(.small)
        }
    }
}

/// The per-device desktop size, macOS Displays style: each choice with the
/// exact desktop it gives underneath, and the stream when it is not 1:1.
@MainActor
struct DisplaySizePicker: View {
    @ObservedObject var session: DeviceSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Display size").font(.headline)
            Picker("Display size", selection: Binding(
                get: { session.displaySize },
                set: { session.setDisplaySize($0) })) {
                ForEach(session.displaySizeOutcomes, id: \.choice) { outcome in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(outcome.choice.title)
                        Text(caption(for: outcome))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    .tag(outcome.choice)
                }
            }
            .pickerStyle(.radioGroup)
            .labelsHidden()
        }
        .padding(14)
        .fixedSize()
        .onAppear { session.refreshDisplaySize() }
    }

    private func caption(for outcome: DisplaySizeOutcome) -> String {
        let sameAsDefault = outcome.choice != .default
            && outcome.desktop == session.displaySizeOutcomes.first(where: { $0.choice == .default })?.desktop
        return outcome.caption + (sameAsDefault ? String(localized: " (same as Default)") : "")
    }
}

