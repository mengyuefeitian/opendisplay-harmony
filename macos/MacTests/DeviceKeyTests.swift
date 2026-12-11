import XCTest

/// The session key is a device id, not a transport id. These lock in the
/// contract that made the two-transport mess possible to have in the first
/// place: a phone attached over hdc and the same phone discovered over Bonjour
/// must land on one key, and a key must survive a rename.
final class DeviceKeyTests: XCTestCase {

    private let install = "6e4ff62d-18a5-4151-959c-8ca117a439b9"

    func testInstallIDRoundTrip() {
        let key = DeviceKey.install(install)
        XCTAssertEqual(key, "d:6e4ff62d-18a5-4151-959c-8ca117a439b9")
        XCTAssertEqual(DeviceKey.installID(in: key), install)
    }

    func testTransportKeysCarryNoInstallID() {
        for placeholder in ["hdc:4VF0225722012322", "wifi:HuaweiPura80Pro",
                            "usb:00008110-001A2C3E0E91801E", "d:", "usb:first"] {
            XCTAssertNil(DeviceKey.installID(in: placeholder), placeholder)
        }
    }

    func testUsableRejectsBlankIDs() {
        XCTAssertTrue(DeviceKey.usable(install))
        XCTAssertFalse(DeviceKey.usable(nil))
        XCTAssertFalse(DeviceKey.usable(""))
        XCTAssertFalse(DeviceKey.usable("   "))
        XCTAssertFalse(DeviceKey.usable("\n\t"))
    }

    /// A first-ever hdc dial has only the serial, so it starts on a
    /// placeholder and takes the canonical key when the hello names the phone.
    func testPlaceholderIsPromotedByTheHandshake() {
        XCTAssertEqual(DeviceKey.adopted(current: "hdc:4VF0225722012322",
                                        installID: install, takenKeys: []),
                       DeviceKey.install(install))
        XCTAssertEqual(DeviceKey.adopted(current: "wifi:HuaweiPura80Pro",
                                        installID: install, takenKeys: []),
                       DeviceKey.install(install))
    }

    /// Renaming the phone changes the Bonjour service name, which changes the
    /// placeholder — and must change nothing else.
    func testRenameDoesNotChangeTheKeyOnceKnown() {
        let canonical = DeviceKey.install(install)
        XCTAssertNil(DeviceKey.adopted(current: canonical, installID: install, takenKeys: []))
    }

    func testUnusableIDLeavesTheKeyAlone() {
        XCTAssertNil(DeviceKey.adopted(current: "hdc:4VF0225722012322",
                                       installID: nil, takenKeys: []))
        XCTAssertNil(DeviceKey.adopted(current: "hdc:4VF0225722012322",
                                       installID: " ", takenKeys: []))
    }

    /// Two live sessions for one piece of hardware: giving both the same key
    /// would make one of them unreachable, so the second stays on its
    /// placeholder until `dedupeSessions` collapses the pair.
    func testKeyAlreadyTakenByAnotherSessionIsNotAdopted() {
        let canonical = DeviceKey.install(install)
        XCTAssertNil(DeviceKey.adopted(current: "wifi:HuaweiPura80Pro",
                                       installID: install, takenKeys: [canonical]))
    }

    func testInstallIDIsTrimmed() {
        XCTAssertEqual(DeviceKey.adopted(current: "hdc:4VF0225722012322",
                                        installID: "  \(install)\n", takenKeys: []),
                       DeviceKey.install(install))
    }

    /// Lookup order for a device row: the install-id key first, then the key
    /// the session was created under before a handshake named the device.
    /// Returned as strings on purpose — the crash this replaced came from the
    /// fallback calling `session(for:)` with a target, which is the same
    /// overload, so a miss recursed until the stack guard faulted.
    func testSessionLookupTriesTheCanonicalKeyThenTheTransportKey() {
        let canonical = DeviceKey.install(install)
        XCTAssertEqual(SenderController.sessionKeyCandidates(canonical: canonical,
                                                            transport: "wifi:HuaweiPura80Pro"),
                       [canonical, "wifi:HuaweiPura80Pro"])
        // Nothing learned yet: one lookup, not the same key twice.
        XCTAssertEqual(SenderController.sessionKeyCandidates(canonical: "hdc:4VF0225722012322",
                                                            transport: "hdc:4VF0225722012322"),
                       ["hdc:4VF0225722012322"])
    }
}
