import Foundation
import CoreBluetooth

/// Runtime configuration for the BLE probe.
///
/// Every value is read from the app's Info.plist, so no device name, service
/// UUID or other identifier is baked into source. See `Info.plist.template`
/// for the keys and `README.md` for setup.
///
/// Service UUIDs are stored as *strings* rather than `CBUUID`: CoreBluetooth
/// types carry no `Sendable` annotation, so holding them would make this
/// `Sendable` conformance invalid.
struct BLEConfiguration: Sendable {

    // MARK: - Keys

    private enum PlistKey {
        static let deviceNameFilter   = "BLEDeviceNameFilter"
        static let targetServiceUUIDs = "BLETargetServiceUUIDs"
        static let scanDuration       = "BLEScanDurationSeconds"
        static let allowDuplicates    = "BLEAllowDuplicateDiscoveries"
        static let autoSubscribe      = "BLEAutoSubscribeToNotifications"
    }

    // MARK: - Defaults

    private enum Default {
        static let scanDuration: TimeInterval = 30
        static let allowDuplicates = true
        static let autoSubscribe = true
    }

    // MARK: - Properties

    /// Case-insensitive substring matched against peripheral names.
    /// `nil` means "accept every peripheral".
    let deviceNameFilter: String?

    /// Validated, canonical service UUID strings. Empty means "scan for all".
    let targetServiceUUIDStrings: [String]

    /// Seconds to scan before stopping automatically.
    let scanDuration: TimeInterval

    /// When true, CoreBluetooth reports a peripheral on every advertisement
    /// rather than once, which keeps RSSI and manufacturer data live at the
    /// cost of extra radio wake-ups.
    let allowDuplicates: Bool

    /// Whether to subscribe to every notify/indicate characteristic as soon as
    /// it is discovered.
    let autoSubscribe: Bool

    /// Plist entries that could not be parsed, surfaced so a typo shows up in
    /// the log instead of silently narrowing the scan.
    let invalidServiceUUIDStrings: [String]

    /// Built on demand at the CoreBluetooth call sites. Safe because every
    /// string was validated by `canonicalUUIDString` first.
    var targetServiceUUIDs: [CBUUID] {
        targetServiceUUIDStrings.map { CBUUID(string: $0) }
    }

    // MARK: - Init

    init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]

        let rawFilter = (info[PlistKey.deviceNameFilter] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        deviceNameFilter = (rawFilter?.isEmpty ?? true) ? nil : rawFilter

        var valid: [String] = []
        var invalid: [String] = []
        if let raw = info[PlistKey.targetServiceUUIDs] as? String {
            let tokens = raw
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for token in tokens {
                if let canonical = BLEConfiguration.canonicalUUIDString(token) {
                    valid.append(canonical)
                } else {
                    invalid.append(token)
                }
            }
        }
        targetServiceUUIDStrings = valid
        invalidServiceUUIDStrings = invalid

        // Read numerics through NSNumber: a plist <integer> bridges to
        // NSNumber, and `as? TimeInterval` on it is not reliable across
        // platforms. Values <= 0 fall back to the default.
        if let number = info[PlistKey.scanDuration] as? NSNumber,
           number.doubleValue > 0 {
            scanDuration = number.doubleValue
        } else {
            scanDuration = Default.scanDuration
        }

        allowDuplicates = (info[PlistKey.allowDuplicates] as? NSNumber)?.boolValue
            ?? Default.allowDuplicates

        autoSubscribe = (info[PlistKey.autoSubscribe] as? NSNumber)?.boolValue
            ?? Default.autoSubscribe
    }

    // MARK: - UUID validation

    /// Validates a user-supplied UUID and returns it in a form
    /// `CBUUID(string:)` accepts.
    ///
    /// `CBUUID(string:)` raises `NSInternalInconsistencyException` on anything
    /// outside the 4-character, 8-character and *hyphenated* 36-character
    /// forms, so an unhyphenated 32-character run has to be reformatted rather
    /// than passed through.
    static func canonicalUUIDString(_ token: String) -> String? {
        let stripped = token
            .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespaces)
            .uppercased()

        // 16-bit ("180F") and 32-bit ("0000180F") forms.
        if stripped.count == 4 || stripped.count == 8 {
            return stripped.allSatisfy(\.isHexDigit) ? stripped : nil
        }

        // Unhyphenated 128-bit run — insert the 8-4-4-4-12 hyphens.
        if stripped.count == 32, stripped.allSatisfy(\.isHexDigit) {
            return BLEConfiguration.hyphenate(stripped)
        }

        // Already hyphenated 128-bit form.
        if stripped.count == 36 {
            let groups = stripped.split(separator: "-", omittingEmptySubsequences: false)
            guard groups.map(\.count) == [8, 4, 4, 4, 12],
                  groups.allSatisfy({ $0.allSatisfy(\.isHexDigit) })
            else { return nil }
            return stripped
        }

        return nil
    }

    /// Inserts 8-4-4-4-12 hyphens into a bare 32-character hex run.
    private static func hyphenate(_ run: String) -> String {
        var result = ""
        for (offset, character) in run.enumerated() {
            if [8, 12, 16, 20].contains(offset) { result.append("-") }
            result.append(character)
        }
        return result
    }

    // MARK: - Helpers

    /// Whether a discovered peripheral's name passes the configured filter.
    func matches(peripheralName name: String?) -> Bool {
        guard let filter = deviceNameFilter else { return true }
        guard let name else { return false }
        return name.localizedCaseInsensitiveContains(filter)
    }

    /// A one-line summary for the log, so a run is self-documenting.
    var summary: String {
        [
            "name filter: \(deviceNameFilter.map { "\"\($0)\"" } ?? "none")",
            "services: \(targetServiceUUIDStrings.isEmpty ? "all" : targetServiceUUIDStrings.joined(separator: ","))",
            "duration: \(Int(scanDuration))s",
            "duplicates: \(allowDuplicates ? "on" : "off")",
            "auto-subscribe: \(autoSubscribe ? "on" : "off")",
        ].joined(separator: " · ")
    }
}
