import XCTest

/// hdc's CLI output is the only source of truth here — no API, no protocol doc.
/// These lock in the two shapes that actually showed up on a device
/// (hdc 3.2.0f) plus the older two-column form, because a misparse does not
/// fail loudly: it just makes the watcher create another forward every tick.
final class HdcTests: XCTestCase {

    // MARK: - fport ls

    func testForwardLineWithTargetKey() {
        let line = "4VF0225722012322    tcp:59697 tcp:9000    [Forward]"
        let forwards = Hdc.parseForwards(line)
        XCTAssertEqual(forwards, [Hdc.Forward(serial: "4VF0225722012322",
                                              localPort: 59697, remotePort: 9000)])
    }

    func testForwardLineWithoutTargetKey() {
        // Older builds print the ports alone; the key then stays empty and the
        // watcher falls back to creating its own forward.
        let forwards = Hdc.parseForwards("tcp:9100 tcp:9000 [Forward]")
        XCTAssertEqual(forwards, [Hdc.Forward(serial: "", localPort: 9100, remotePort: 9000)])
    }

    func testEmptyForwardTableParsesToNothing() {
        XCTAssertTrue(Hdc.parseForwards("[Empty]").isEmpty)
        XCTAssertTrue(Hdc.parseForwards("").isEmpty)
    }

    func testSeveralForwardsKeepTheirOwnKey() {
        // Two devices must not be confused: the key is what keeps a leftover
        // forward from being reclaimed for the wrong device.
        let output = """
        4VF0225722012322    tcp:49546 tcp:9000    [Forward]
        4VF0225722012323    tcp:50158 tcp:9000    [Forward]
        """
        let forwards = Hdc.parseForwards(output)
        XCTAssertEqual(forwards.map(\.serial), ["4VF0225722012322", "4VF0225722012323"])
        XCTAssertEqual(forwards.map(\.localPort), [49546, 50158])
    }

    func testForwardToAnotherPortIsNotOurReceiver() {
        let forwards = Hdc.parseForwards("4VF0225722012322    tcp:7000 tcp:5000    [Forward]")
        XCTAssertEqual(forwards.first?.remotePort, 5000)
        XCTAssertNotEqual(forwards.first?.remotePort, Hdc.receiverPort)
    }

    // MARK: - list targets -v

    func testTargetLine() {
        let devices = Hdc.parseTargets("4VF0225722012322\tUSB\tConnected")
        XCTAssertEqual(devices, [Hdc.ListedDevice(serial: "4VF0225722012322",
                                                  state: "Connected", transport: "USB")])
    }

    func testOfflineTargetStillParses() {
        // A cabled but unprepared device is normal; the watcher keeps polling
        // instead of dropping it.
        let devices = Hdc.parseTargets("4VF0225722012322 USB Offline")
        XCTAssertEqual(devices.first?.state, "Offline")
    }

    func testDiagnosticLinesAreNotDevices() {
        XCTAssertTrue(Hdc.parseTargets("[Empty]").isEmpty)
        XCTAssertTrue(Hdc.parseTargets("[Fail]Execute command need connect-key?").isEmpty)
    }

    // MARK: - HdcPresence (unplug detection)

    /// One missed poll is not an unplug: `hdc kill` empties the listing for a
    /// beat while the server restarts, and dropping the session there would
    /// cost a stream restart for nothing.
    func testSingleMissedPollIsNotADeparture() {
        var presence = HdcPresence()
        XCTAssertEqual(presence.update(ready: ["A"]), [])
        XCTAssertEqual(presence.update(ready: []), [])
        XCTAssertTrue(presence.ready.contains("A"))
    }

    func testTwoConsecutiveMissesReportDeparture() {
        var presence = HdcPresence()
        _ = presence.update(ready: ["A"])
        XCTAssertEqual(presence.update(ready: []), [])
        XCTAssertEqual(presence.update(ready: []), ["A"])
        XCTAssertFalse(presence.ready.contains("A"))
    }

    /// A device that comes back between two polls resets the counter, so the
    /// next real unplug still needs its own two misses.
    func testReappearanceResetsTheAbsenceCounter() {
        var presence = HdcPresence()
        _ = presence.update(ready: ["A"])
        _ = presence.update(ready: [])            // miss 1
        _ = presence.update(ready: ["A"])         // back
        XCTAssertEqual(presence.update(ready: []), [])   // miss 1 again
        XCTAssertEqual(presence.update(ready: []), ["A"])
    }

    /// After a departure is reported the serial leaves `ready`; a replug
    /// re-adds it silently, and the next unplug is reported again.
    func testDepartureIsReportedOncePerUnplug() {
        var presence = HdcPresence()
        _ = presence.update(ready: ["A"])
        _ = presence.update(ready: [])
        XCTAssertEqual(presence.update(ready: []), ["A"])
        XCTAssertEqual(presence.update(ready: []), [])   // stays gone, no repeat
        XCTAssertEqual(presence.update(ready: ["A"]), []) // replugged
        _ = presence.update(ready: [])
        XCTAssertEqual(presence.update(ready: []), ["A"])
    }

    /// Two devices on the same Mac: losing one must not touch the other.
    func testDevicesAreTrackedIndependently() {
        var presence = HdcPresence()
        _ = presence.update(ready: ["A", "B"])
        _ = presence.update(ready: ["A"])
        XCTAssertEqual(presence.update(ready: ["A"]), ["B"])
        XCTAssertEqual(presence.ready, ["A"])
    }

    /// A threshold of 1 (used by tests, not by the app) reports on the very
    /// first miss.
    func testThresholdIsHonoured() {
        var presence = HdcPresence(absentThreshold: 1)
        _ = presence.update(ready: ["A"])
        XCTAssertEqual(presence.update(ready: []), ["A"])
        XCTAssertEqual(HdcPresence(absentThreshold: 0).absentThreshold, 1)
    }

    // MARK: - Row label

    /// The sequence a rename walks through on a real device: connected under
    /// the old name, renamed on the phone, disconnected, then reconnected.
    func testRenameKeepsTheLastNameWhileDisconnected() {
        let serial = "4VF0225722012322"
        // Connected before the rename: `hello` said "HarmonyOS".
        XCTAssertEqual(Hdc.displayName(serviceName: nil, liveKind: "HarmonyOS",
                                       lastName: "HarmonyOS", productName: "HUAWEI Pura 80 Pro",
                                       serial: serial),
                       "HarmonyOS")
        // Renamed, then dropped: nothing live, the cache still says the old name
        // — showing it beats showing the serial.
        XCTAssertEqual(Hdc.displayName(serviceName: nil, liveKind: nil,
                                       lastName: "HarmonyOS", productName: "HUAWEI Pura 80 Pro",
                                       serial: serial),
                       "HarmonyOS")
        // Reconnected: the fresh `hello` wins immediately.
        XCTAssertEqual(Hdc.displayName(serviceName: nil, liveKind: "客厅的手机",
                                       lastName: "HarmonyOS", productName: "HUAWEI Pura 80 Pro",
                                       serial: serial),
                       "客厅的手机")
    }

    /// Ordering is the contract: a live `hello` beats a stale Bonjour name,
    /// because the device that is connected right now is the authority on what
    /// it is called. A rename therefore lands on the next handshake instead of
    /// waiting for mDNS to catch up.
    func testDisplayNameOrderAndFallbacks() {
        let serial = "4VF0225722012322"
        XCTAssertEqual(Hdc.displayName(serviceName: "Pura-客厅", liveKind: "HarmonyOS",
                                       lastName: "Old", productName: "HUAWEI Pura 80 Pro",
                                       serial: serial),
                       "HarmonyOS")
        // Not connected, but the service is advertising a name → that name.
        XCTAssertEqual(Hdc.displayName(serviceName: "Pura-客厅", liveKind: nil,
                                       lastName: "Old", productName: "HUAWEI Pura 80 Pro",
                                       serial: serial),
                       "Pura-客厅")
        // Never connected: no cache, no live kind → the model, not the serial.
        XCTAssertEqual(Hdc.displayName(serviceName: nil, liveKind: nil,
                                       lastName: nil, productName: "HUAWEI Pura 80 Pro",
                                       serial: serial),
                       "HUAWEI Pura 80 Pro")
        // hdc could not be asked for a model either → the serial is all there is.
        XCTAssertEqual(Hdc.displayName(serviceName: nil, liveKind: nil,
                                       lastName: nil, productName: nil,
                                       serial: serial),
                       serial)
        // A blank or whitespace-only name must not produce an empty row.
        XCTAssertEqual(Hdc.displayName(serviceName: " ", liveKind: "",
                                       lastName: nil, productName: nil,
                                       serial: serial),
                       serial)
    }

    // MARK: - Identity

    /// The rule the device list depends on: only an install id proves two
    /// sightings are one device. A model name is shared by every unit of that
    /// model, and a service name is whatever the user last typed, so matching
    /// either one merges unrelated hardware.
    func testIdentityIsTheInstallIDNeverAName() {
        // Two phones of the same model: same label, different ids.
        XCTAssertFalse(Hdc.sameHardware(installID: "6e4ff62d-18a5-4151-959c-8ca117a439b9",
                                        advertisedID: "0b1c2d3e-4f50-6172-8394-a5b6c7d8e9f0"))
        // The same phone across a rename: id unchanged → still one device.
        XCTAssertTrue(Hdc.sameHardware(installID: "6e4ff62d-18a5-4151-959c-8ca117a439b9",
                                       advertisedID: "6e4ff62d-18a5-4151-959c-8ca117a439b9"))
        // No id on either side (never connected, or a pre-TXT receiver) is
        // "cannot tell" — the rows stay separate rather than guessed together.
        XCTAssertFalse(Hdc.sameHardware(installID: nil, advertisedID: nil))
        XCTAssertFalse(Hdc.sameHardware(installID: nil, advertisedID: "abc"))
        XCTAssertFalse(Hdc.sameHardware(installID: "abc", advertisedID: nil))
        XCTAssertFalse(Hdc.sameHardware(installID: "", advertisedID: ""))
    }

    // MARK: - Display identity

    /// The screen's saved position must survive a transport change, so the
    /// key names the device. These four cases are exactly what a cable pull
    /// and a replug walk through.
    func testDisplayIdentityFollowsTheDeviceNotTheTransport() {
        let serial = "4VF0225722012322"
        let install = "6e4ff62d-18a5-4151-959c-8ca117a439b9"
        let bySerial = [serial: install]

        // On the wire: the hardware serial.
        XCTAssertEqual(Hdc.displayIdentityKey(serial: serial, advertisedID: nil,
                                              serviceName: nil,
                                              installIDBySerial: bySerial),
                       "hdc:\(serial)")

        // Same phone over WiFi: its TXT id resolves back to the serial, so it
        // inherits that identity and the panel keeps its position.
        XCTAssertEqual(Hdc.displayIdentityKey(serial: nil, advertisedID: install,
                                              serviceName: "HuaweiPura80Pro",
                                              installIDBySerial: bySerial),
                       "hdc:\(serial)")

        // A rename changes the service name and nothing else.
        XCTAssertEqual(Hdc.displayIdentityKey(serial: nil, advertisedID: install,
                                              serviceName: "客厅的手机",
                                              installIDBySerial: bySerial),
                       "hdc:\(serial)")

        // Never seen over hdc: the service name is all WiFi offers.
        XCTAssertEqual(Hdc.displayIdentityKey(serial: nil, advertisedID: "other-id",
                                              serviceName: "iPhone", installIDBySerial: bySerial),
                       "wifi:iPhone")

        // No id and no usable name: one bucket, rather than a crash or a
        // random key.
        XCTAssertEqual(Hdc.displayIdentityKey(serial: nil, advertisedID: nil,
                                              serviceName: nil,
                                              installIDBySerial: bySerial),
                       "wifi:unknown")
    }

    /// hdc keeps listing an unplugged device as `Offline` with an empty
    /// forward table. Letting that claim "the cable will take it" made the app
    /// skip the WiFi dial and then decline the hdc dial too — visible on both
    /// transports, connected on neither.
    func testCableOwnsDialRequiresAUsableTarget() {
        XCTAssertTrue(Hdc.cableOwnsDial(ready: true, hasForward: true, optedOut: false))
        XCTAssertFalse(Hdc.cableOwnsDial(ready: false, hasForward: true, optedOut: false))
        XCTAssertFalse(Hdc.cableOwnsDial(ready: true, hasForward: false, optedOut: false))
        XCTAssertFalse(Hdc.cableOwnsDial(ready: true, hasForward: true, optedOut: true))
    }

    // MARK: - executableURL

    private func makeExecutable(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        XCTAssertTrue(FileManager.default.createFile(atPath: url.path, contents: Data()))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    /// The bundled copy must win over anything else on the machine, otherwise
    /// a stale SDK hdc would silently override the one shipped in the DMG.
    func testBundledHdcTakesPrecedenceOverPath() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hdc-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appendingPathComponent("Resources")
        let pathDir = root.appendingPathComponent("bin")
        let bundled = resources.appendingPathComponent("hdc-tools/hdc")
        let onPath = pathDir.appendingPathComponent("hdc")
        try makeExecutable(bundled)
        try makeExecutable(onPath)

        let resolved = Hdc.executableURL(environment: ["PATH": pathDir.path],
                                        homeDirectory: root,
                                        bundleResourceURL: resources)
        XCTAssertEqual(resolved?.standardizedFileURL.path, bundled.standardizedFileURL.path)
    }

    /// No bundled copy → fall back to the existing search (SDK env before
    /// PATH, same order as before), so local builds without hdc-tools keep
    /// working. Uses DEVECO_SDK_HOME so the fixed /Applications DevEco path on
    /// a dev machine cannot shadow the fixture.
    func testFallsBackToSDKWhenBundleHasNoHdc() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hdc-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appendingPathComponent("Resources")
        let sdk = root.appendingPathComponent("sdk")
        let sdkHdc = sdk.appendingPathComponent("default/openharmony/toolchains/hdc")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        try makeExecutable(sdkHdc)

        let resolved = Hdc.executableURL(environment: ["DEVECO_SDK_HOME": sdk.path],
                                        homeDirectory: root,
                                        bundleResourceURL: resources)
        XCTAssertEqual(resolved?.standardizedFileURL.path, sdkHdc.standardizedFileURL.path)
    }

    /// A plain file in hdc-tools/ without the executable bit is not a usable
    /// hdc, and must not shadow a working one elsewhere.
    func testNonExecutableBundleFileIsIgnored() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("hdc-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appendingPathComponent("Resources")
        let bundled = resources.appendingPathComponent("hdc-tools/hdc")
        try FileManager.default.createDirectory(at: bundled.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        XCTAssertTrue(FileManager.default.createFile(atPath: bundled.path, contents: Data()))
        let sdk = root.appendingPathComponent("sdk")
        let sdkHdc = sdk.appendingPathComponent("default/openharmony/toolchains/hdc")
        try makeExecutable(sdkHdc)

        let resolved = Hdc.executableURL(environment: ["DEVECO_SDK_HOME": sdk.path],
                                        homeDirectory: root,
                                        bundleResourceURL: resources)
        XCTAssertEqual(resolved?.standardizedFileURL.path, sdkHdc.standardizedFileURL.path)
    }
}
