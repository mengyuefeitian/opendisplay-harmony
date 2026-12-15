// HDC-backed HarmonyOS device discovery and TCP forwarding.
//
// A HarmonyOS receiver listens on the device at TCP :9000. That port cannot
// be dialed directly over an hdc USB connection, so the Mac asks hdc to
// forward a free loopback port (`hdc -t <key> fport tcp:<port> tcp:9000`).
// The sender then uses its normal TCP transport against 127.0.0.1:<port>.
//
// Two things differ from adb (Mac/Adb.swift):
//   * hdc has no `tcp:0` allocation, so this side binds :0, reads the port
//     back and releases it before handing it to hdc.
//   * `hdc list targets -v` reports the transport and state, not a model
//     name, so the row falls back to the serial until a hello arrives.

import Foundation

struct HdcDevice: Hashable, Identifiable {
    let serial: String
    let name: String
    let state: String
    let localPort: UInt16?

    var id: String { serial }
    var ready: Bool { state == "Connected" && localPort != nil }

    var connectionHint: String {
        switch state {
        case "Connected" where localPort == nil:
            return "HDC · Unable to forward port \(Hdc.receiverPort)"
        case "Offline":
            return "HDC · Device offline"
        case "Unauthorized":
            return "HDC · Allow debugging on the device"
        default:
            return "HDC"
        }
    }
}

enum Hdc {
    static let receiverPort: UInt16 = 9000

    struct ListedDevice: Equatable {
        let serial: String
        let state: String
        let transport: String
    }

    struct Forward: Equatable {
        /// Target key the forward belongs to; empty when hdc omits it (older
        /// builds print the two ports alone).
        let serial: String
        let localPort: UInt16
        let remotePort: UInt16
    }

    enum Failure: Error, LocalizedError {
        case unavailable
        case command(String)

        var errorDescription: String? {
            switch self {
            case .unavailable:
                return "hdc is not installed"
            case .command(let detail):
                return detail.isEmpty ? "hdc command failed" : detail
            }
        }
    }

    /// GUI apps do not inherit the interactive shell's PATH. Prefer the copy
    /// shipped inside the app bundle (build.sh puts hdc and its
    /// libusb_shared.dylib in Contents/Resources/hdc-tools/), then fall back to
    /// the DevEco Studio SDK and the usual Homebrew locations.
    static func executableURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        bundleResourceURL: URL? = Bundle.main.resourceURL
    ) -> URL? {
        var candidates: [URL] = []
        if let bundleResourceURL {
            candidates.append(bundleResourceURL.appendingPathComponent("hdc-tools/hdc"))
        }
        for key in ["DEVECO_SDK_HOME", "HOS_SDK_HOME", "OHOS_SDK_HOME"] {
            if let root = environment[key], !root.isEmpty {
                let base = URL(fileURLWithPath: root)
                candidates.append(base.appendingPathComponent("default/openharmony/toolchains/hdc"))
                candidates.append(base.appendingPathComponent("openharmony/toolchains/hdc"))
            }
        }
        candidates.append(URL(fileURLWithPath:
            "/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/toolchains/hdc"))
        candidates.append(homeDirectory
            .appendingPathComponent("Library/Huawei/Sdk/openharmony/toolchains/hdc"))
        for directory in (environment["PATH"] ?? "").split(separator: ":") {
            candidates.append(URL(fileURLWithPath: String(directory))
                .appendingPathComponent("hdc"))
        }
        candidates.append(URL(fileURLWithPath: "/opt/homebrew/bin/hdc"))
        candidates.append(URL(fileURLWithPath: "/usr/local/bin/hdc"))

        var seen = Set<String>()
        return candidates.first { candidate in
            let path = candidate.standardizedFileURL.path
            guard seen.insert(path).inserted else { return false }
            return FileManager.default.isExecutableFile(atPath: path)
        }
    }

    static func listTargets(using executable: URL) throws -> [ListedDevice] {
        parseTargets(try run(["list", "targets", "-v"], using: executable))
    }

    /// Parse `hdc list targets -v`:
    ///   `4VF0225722012322   USB   Connected   localhost   hdc`
    /// Non-ready rows are retained so the UI can say "offline" instead of
    /// looking as if no device was attached.
    static func parseTargets(_ output: String) -> [ListedDevice] {
        output.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let fields = rawLine.split(whereSeparator: \.isWhitespace)
            guard fields.count >= 3 else { return nil }
            let serial = String(fields[0])
            // `[Empty]` and `[Fail]...` diagnostic lines are not devices.
            guard !serial.hasPrefix("[") else { return nil }
            let transport = String(fields[1])
            guard transport == "USB" || transport == "TCP" else { return nil }
            return ListedDevice(serial: serial,
                                state: String(fields[2]),
                                transport: transport)
        }
    }

    static func listForwards(using executable: URL) throws -> [Forward] {
        parseForwards(try run(["fport", "ls"], using: executable))
    }

    /// Parse `hdc fport ls`. hdc 3.2.0f prefixes each task with the target key:
    ///   `4VF0225722012322    tcp:59697 tcp:9000    [Forward]`
    /// Older builds print the two ports alone (`tcp:9100 tcp:9000 [Forward]`).
    /// So take the port-shaped fields in order instead of fixed columns —
    /// reading column 0 as the local port silently parsed to nothing on a real
    /// device, and the watcher then created a fresh forward on every 2 s tick.
    /// `[Empty]` (no tasks) parses to no rows.
    ///
    /// The key matters: without it a leftover forward cannot be attributed to a
    /// device, and reclaiming one would silently point the sender at another
    /// device's port.
    static func parseForwards(_ output: String) -> [Forward] {
        output.split(whereSeparator: \.isNewline).compactMap { rawLine in
            let fields = rawLine.split(whereSeparator: \.isWhitespace)
            let ports = fields.compactMap { tcpPort(String($0)) }
            guard ports.count >= 2 else { return nil }
            // The key is the first token that is not a port or the `[Forward]`
            // state tag; absence is normal on older hdc.
            let key = fields.lazy
                .map(String.init)
                .first { tcpPort($0) == nil && !$0.hasPrefix("[") } ?? ""
            return Forward(serial: key, localPort: ports[0], remotePort: ports[1])
        }
    }

    /// hdc cannot allocate a port atomically (`tcp:0` is adb-only), so bind
    /// :0, read the kernel's choice back and release it. The tiny window
    /// before hdc claims the port is acceptable: a lost race surfaces as a
    /// failed forward, and the watcher retries on its next tick.
    static func reserveLocalPort() throws -> UInt16 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure.command("socket() failed") }
        defer { close(fd) }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { throw Failure.command("bind() failed") }

        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &actual) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        guard named == 0 else { throw Failure.command("getsockname() failed") }
        let port = UInt16(bigEndian: actual.sin_port)
        guard port > 0 else { throw Failure.command("getsockname() returned port 0") }
        return port
    }

    /// Prefer the prior local port after a quick detach/reattach so an active
    /// sender can reconnect to the same endpoint. If it has been claimed in
    /// the meantime, reserve a fresh one.
    /// hdc reports no device name of its own, so the list had to show the bare
    /// serial. The product name is a far better label — "HUAWEI Pura 80 Pro"
    /// instead of "4VF0225722012322" — and it is the only name hdc can reach:
    /// the name a user renames in Settings → About is not exposed as a param
    /// (`const.settings.device_name`, `persist.sys.device.name` and
    /// `const.product.devicename` all fail with errNum 1002/106).
    ///
    /// Costs one extra hdc process, so the watcher reads it once per serial
    /// and caches it; the value cannot change while the same device is
    /// attached.
    static func productName(serial: String, using executable: URL) -> String? {
        guard let output = try? run(
            ["-t", serial, "shell", "param", "get", "const.product.name"],
            using: executable) else { return nil }
        let name = output.trimmingCharacters(in: .whitespacesAndNewlines)
        // A failed `param get` prints "Get parameter … fail! errNum is: 106!".
        guard !name.isEmpty, !name.hasPrefix("Get parameter"), !name.hasPrefix("[")
        else { return nil }
        return name
    }

    /// Are these two sightings the same physical device?
    ///
    /// Only the install id counts. The model name (`HUAWEI Pura 80 Pro`) is
    /// identical across every unit of a model and the service name changes
    /// whenever the user renames the phone, so neither can identify hardware.
    /// Missing ids mean "cannot tell" — the caller must keep two rows rather
    /// than guess.
    static func sameHardware(installID: String?, advertisedID: String?) -> Bool {
        guard let installID, !installID.isEmpty,
              let advertisedID, !advertisedID.isEmpty else { return false }
        return installID == advertisedID
    }

    /// Whether the cable is really going to take this device's session, which
    /// is what entitles it to hold the WiFi dial back.
    ///
    /// `ready` is the part that bit: hdc keeps listing a serial whose cable was
    /// pulled — as `Offline`, with an empty forward table. Counting that as
    /// "on the cable" made the app skip the WiFi dial *and* decline the hdc
    /// dial, leaving a device visible on both transports and connected on
    /// neither (field-tested 2026-12-10, the first relaunch after unplugging).
    static func cableOwnsDial(ready: Bool, hasForward: Bool, optedOut: Bool) -> Bool {
        ready && hasForward && !optedOut
    }

    /// The key macOS remembers a device's screen position under.
    ///
    /// It must name the *device*, not the transport: a session can move
    /// between hdc and WiFi while keeping its virtual display, and if the key
    /// followed the transport the panel would come back as a new monitor and
    /// land somewhere else in the arrangement. hdc's serial is hardware-stable,
    /// so a WiFi service carrying the install id of a phone we have streamed
    /// with over hdc adopts that phone's key — pull the cable and the screen
    /// stays exactly where it was.
    ///
    /// A receiver never seen over hdc keeps its service name, which is the
    /// best stable thing WiFi alone offers.
    static func displayIdentityKey(serial: String?, advertisedID: String?,
                                   serviceName: String?,
                                   installIDBySerial: [String: String]) -> String {
        if let serial, !serial.isEmpty { return "hdc:\(serial)" }
        if let advertisedID, !advertisedID.isEmpty,
           let serial = installIDBySerial.first(where: { $0.value == advertisedID })?.key {
            return "hdc:\(serial)"
        }
        if let serviceName, !serviceName.isEmpty { return "wifi:\(serviceName)" }
        return "wifi:unknown"
    }

    /// Row label for an hdc device, in priority order.
    ///
    /// `liveKind` — what the running session's `hello` reported, so a rename
    /// shows up on the next handshake and immediately afterwards; `serviceName`
    /// — the Bonjour name of the same hardware seen on WiFi, which is the best
    /// guess while disconnected; `lastName` — what it called itself the last
    /// time it connected; `productName` — the model, when hdc could be asked;
    /// then the serial.
    ///
    /// A name is a label only. It never decides identity (see `sameHardware`),
    /// which is why a rename cannot disconnect anything: the connect key stays
    /// the same, only this string changes.
    static func displayName(serviceName: String?, liveKind: String?,
                            lastName: String?, productName: String?,
                            serial: String) -> String {
        for candidate in [liveKind, serviceName, lastName, productName] {
            if let value = candidate?.trimmingCharacters(in: .whitespacesAndNewlines),
               !value.isEmpty {
                return value
            }
        }
        return serial
    }

    static func addForward(serial: String, preferredLocalPort: UInt16? = nil,
                           using executable: URL) throws -> UInt16 {
        let existing = (try? listForwards(using: executable)) ?? []
        if let preferred = preferredLocalPort,
           !existing.contains(where: { $0.localPort == preferred }) {
            do {
                try forward(serial: serial, localPort: preferred, using: executable)
                return preferred
            } catch {
                // Port taken between the check and the call — allocate below.
            }
        }
        let port = try reserveLocalPort()
        try forward(serial: serial, localPort: port, using: executable)
        return port
    }

    /// `fport rm` needs both endpoints, not just the local one: passing the
    /// local port alone answers `[Fail]Remove forward ruler failed, ruler is
    /// not exist tcp:<port>` and leaves the rule in place.
    static func removeForward(serial: String, localPort: UInt16,
                              using executable: URL) throws {
        let rule = ["tcp:\(localPort)", "tcp:\(receiverPort)"]
        do {
            try run(["-t", serial, "fport", "rm"] + rule, using: executable)
        } catch {
            // A global forward can be removed without the device online.
            try run(["fport", "rm"] + rule, using: executable)
        }
    }

    private static func forward(serial: String, localPort: UInt16,
                                using executable: URL) throws {
        try run(["-t", serial, "fport",
                 "tcp:\(localPort)", "tcp:\(receiverPort)"], using: executable)
    }

    private static func tcpPort(_ endpoint: String) -> UInt16? {
        guard endpoint.hasPrefix("tcp:") else { return nil }
        return UInt16(endpoint.dropFirst(4))
    }

    @discardableResult
    private static func run(_ arguments: [String], using executable: URL) throws -> String {
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = stdout
        process.standardError = stderr
        do {
            try process.run()
        } catch {
            throw Failure.command(error.localizedDescription)
        }
        process.waitUntilExit()
        let output = String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(),
                            as: UTF8.self)
        let errorOutput = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(),
                                 as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // hdc reports most failures in stdout with exit status 0, so the
        // status alone is not a reliable success signal.
        let detail = errorOutput.isEmpty
            ? output.trimmingCharacters(in: .whitespacesAndNewlines)
            : errorOutput
        guard process.terminationStatus == 0, !output.contains("[Fail]") else {
            throw Failure.command(detail)
        }
        return output
    }
}

/// Tracks which hdc serials are currently ready, tolerating a single missed
/// poll before declaring a device gone.
///
/// Why it exists: hdc has no attach/detach callback, and a session's socket
/// runs over a loopback forward whose listener survives an unplug — so a
/// pulled cable looks like a healthy connection and the replug then matches
/// "a session already covers this device" and never reconnects. The watcher
/// polls every 2 s; one empty poll can also be the hdc server restarting
/// (`hdc kill`), so absence only counts after `absentThreshold` consecutive
/// polls.
struct HdcPresence {
    private(set) var ready: Set<String> = []
    private var absentTicks: [String: Int] = [:]
    let absentThreshold: Int

    init(absentThreshold: Int = 2) {
        self.absentThreshold = max(1, absentThreshold)
    }

    /// Feed one poll. Returns the serials that have now been missing long
    /// enough to be treated as unplugged — those leave `ready`, so a replug
    /// adds them back and reports no second departure.
    mutating func update(ready current: Set<String>) -> Set<String> {
        ready.formUnion(current)
        for serial in current { absentTicks[serial] = nil }
        var gone: Set<String> = []
        for serial in ready.subtracting(current) {
            let ticks = (absentTicks[serial] ?? 0) + 1
            guard ticks >= absentThreshold else {
                absentTicks[serial] = ticks
                continue
            }
            absentTicks[serial] = nil
            ready.remove(serial)
            gone.insert(serial)
        }
        return gone
    }
}

/// hdc has no attach notification API for desktop clients, so poll its cheap
/// target listing on a private queue. Each ready device receives one stable,
/// app-owned port forward, removed when OpenDisplay exits or the device goes.
final class HdcDeviceWatcher {
    private let queue = DispatchQueue(label: "hdc.watcher")
    private let onChange: ([HdcDevice], Bool) -> Void
    private var timer: DispatchSourceTimer?
    private var executable: URL?
    // Keep ports across a temporary detach so reconnects can preserve the
    // loopback endpoint used by an existing MacSender.
    private var ownedPorts: [String: UInt16] = [:]
    // Product names cost an extra hdc process, so they are read once per
    // serial. Cleared for a device when it disappears, so a re-attach re-reads
    // it (a different phone could reuse a serial only after a factory reset,
    // but the cost of being wrong here is a stale label, not a broken link).
    private var productNames: [String: String] = [:]
    private var stopped = false

    init(onChange: @escaping ([HdcDevice], Bool) -> Void) {
        self.onChange = onChange
        queue.async { [weak self] in
            guard let self else { return }
            self.refresh()
            let timer = DispatchSource.makeTimerSource(queue: self.queue)
            // hdc's listing shells out to the server; 2 s is the same cadence
            // the ADB watcher uses and stays cheap on an idle Mac.
            timer.schedule(deadline: .now() + 2, repeating: 2)
            timer.setEventHandler { [weak self] in self?.refresh() }
            timer.resume()
            self.timer = timer
        }
    }

    func stop() {
        queue.sync {
            guard !stopped else { return }
            stopped = true
            timer?.cancel()
            timer = nil
            if let executable {
                for (serial, port) in ownedPorts {
                    try? Hdc.removeForward(serial: serial, localPort: port,
                                           using: executable)
                }
            }
            ownedPorts.removeAll()
        }
    }

    private func refresh() {
        guard !stopped else { return }
        guard let executable = Hdc.executableURL() else {
            self.executable = nil
            publish([], available: false)
            return
        }
        self.executable = executable
        do {
            let listed = try Hdc.listTargets(using: executable)
            let forwards = (try? Hdc.listForwards(using: executable)) ?? []
            var devices: [HdcDevice] = []
            for item in listed {
                var localPort: UInt16?
                if item.state == "Connected" {
                    let remembered = ownedPorts[item.serial]
                    // Forwards this device already owns. A killed app never runs
                    // `stop()`, so these outlive it — adopt the first and drop
                    // the rest instead of accumulating one per launch.
                    let mine = forwards.filter {
                        $0.remotePort == Hdc.receiverPort && $0.serial == item.serial
                    }
                    if let remembered, mine.contains(where: { $0.localPort == remembered }) {
                        localPort = remembered
                    } else if let adopted = mine.min(by: { $0.localPort < $1.localPort }) {
                        ownedPorts[item.serial] = adopted.localPort
                        localPort = adopted.localPort
                        Log.info("hdc forward: reusing \(item.serial) tcp:\(adopted.localPort) from a previous run")
                    } else {
                        do {
                            // Do not replace an unrelated forward that took
                            // our remembered port while this device was away.
                            let reusable = remembered.flatMap { port in
                                forwards.contains(where: { $0.localPort == port })
                                    ? nil : port
                            }
                            let port = try Hdc.addForward(
                                serial: item.serial, preferredLocalPort: reusable,
                                using: executable)
                            ownedPorts[item.serial] = port
                            localPort = port
                            Log.info("hdc forward: \(item.serial) tcp:\(port) -> tcp:\(Hdc.receiverPort)")
                        } catch {
                            Log.info("hdc forward failed for \(item.serial): \(error)")
                        }
                    }
                    // Whatever survived is dead weight: nothing listens on those
                    // ports once the process that asked for them is gone.
                    if let keep = localPort {
                        for stale in mine where stale.localPort != keep && stale.localPort != remembered {
                            do {
                                try Hdc.removeForward(serial: item.serial,
                                                      localPort: stale.localPort,
                                                      using: executable)
                                Log.info("hdc forward: dropped leftover tcp:\(stale.localPort)")
                            } catch {
                                Log.info("hdc forward: could not drop leftover tcp:\(stale.localPort): \(error)")
                            }
                        }
                    }
                }
                if item.state == "Connected", productNames[item.serial] == nil,
                   let product = Hdc.productName(serial: item.serial, using: executable) {
                    productNames[item.serial] = product
                }
                // hdc reports no name of its own: use the product name when it
                // could be read, and fall back to the serial when it could not.
                devices.append(HdcDevice(serial: item.serial,
                                         name: productNames[item.serial] ?? item.serial,
                                         state: item.state, localPort: localPort))
            }
            // Forget names of devices that are gone, so a re-attach re-reads.
            let present = Set(listed.map(\.serial))
            productNames = productNames.filter { present.contains($0.key) }
            publish(devices.sorted { $0.serial < $1.serial }, available: true)
        } catch {
            Log.info("hdc watcher: \(error)")
            publish([], available: true)
        }
    }

    private func publish(_ devices: [HdcDevice], available: Bool) {
        DispatchQueue.main.async { [onChange] in onChange(devices, available) }
    }
}
