// DeviceKey — one device, one key, whichever port it arrives on.
//
// `ConnectionTarget.sessionID` describes a *transport*: `hdc:<serial>` names
// the cable and `wifi:<service name>` names the Bonjour record. Those are the
// only strings each transport can produce *before* a handshake, so sessions
// used to be keyed by them — which meant the same phone had two identities,
// two saved screen positions and two "already connected" checks depending on
// how it happened to be plugged in.
//
// The receiver's install id (`hello.id`, also carried in the Bonjour TXT
// record) is the one value both transports report and that no user action
// changes. That is the device's key. The transport strings are placeholders,
// used only during the first-ever dial before any handshake has revealed it.

import Foundation

enum DeviceKey {
    static let prefix = "d:"

    /// Canonical key for a receiver install id.
    static func install(_ id: String) -> String { prefix + id }

    /// The install id inside a canonical key, nil for a transport placeholder.
    static func installID(in key: String) -> String? {
        guard key.hasPrefix(prefix) else { return nil }
        let id = String(key.dropFirst(prefix.count))
        return id.isEmpty ? nil : id
    }

    /// Whether a string is usable as an identity at all: an id copied from a
    /// hello or a TXT record, not blank, not whitespace.
    static func usable(_ id: String?) -> Bool {
        guard let id else { return false }
        return !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The key a session should carry once a handshake reported `installID`.
    ///
    /// Returns nil — meaning "leave it alone" — when the key is already
    /// canonical, when the id is unusable, or when another live session
    /// already holds that key. That last case is two sessions for one piece of
    /// hardware; `dedupeSessions` has to collapse them first, because giving
    /// two objects the same key would make one of them unfindable.
    static func adopted(current: String, installID: String?,
                        takenKeys: Set<String>) -> String? {
        guard usable(installID), let id = installID else { return nil }
        let canonical = install(id.trimmingCharacters(in: .whitespacesAndNewlines))
        guard current != canonical, !takenKeys.contains(canonical) else { return nil }
        return canonical
    }
}
