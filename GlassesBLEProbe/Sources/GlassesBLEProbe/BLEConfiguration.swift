import Foundation
import CoreBluetooth

/// Runtime configuration for the BLE probe.
///
/// Every value is read from the app's Info.plist, so no device name, service
/// UUID or other identifier is baked into source. See `Info.plist.template`
/// for the keys and `README.md` for setup.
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
    /// `nil` or empty means "accept every peripheral".
    let deviceNameFilter: String?

    /// Service UUIDs passed to `scanForPeripherals(withServices:)`.
    /// Empty means "scan for everything".
    let targetServiceUUIDs: [CBUUID]

    /// Seconds to scan before stopping automatically.
    let scanDuration: TimeInterval

    /// When true, CoreBluetooth reports a peripheral on every advertisement
    /// rather than once, which keeps RSSI and manufacturer data live at the
    /// cost of extra radio wake-ups.
    let allowDuplicates: Bool

    /// Whether to subscribe to every notify/indicate characteristic as soon as
    /// it is discovered.
    let autoSubscribe: Bool

    /// UUID strings from the plist that could not be parsed, surfaced so a
    /// typo shows up in the log instead of silently narrowing the scan.
    let invalidServiceUUIDStrings: [String]

    // MARK: - Init

    init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]

        let rawFilter = (info[PlistKey.deviceNameFilter] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        deviceNameFilter = (rawFilter?.isEmpty ?? true) ? nil : rawFilter

        // Parse the comma-separated UUID list, keeping track of bad entries.
        var parsed: [CBUUID] = []
        var invalid: [String] = []
        if let raw = info[PlistKey.targetServiceUUIDs] as? String {
            let tokens = raw
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            for token in tokens {
                if let uuid = BLEConfiguration.parseUUID(token) {
                    parsed.append(uuid)
                } else {
                    invalid.append(token)
                }
            }
        }
        targetServiceUUIDs = parsed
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

    // MARK: - Helpers

    /// `CBUUID(string:)` traps on malformed input, so validate the shape first.
    /// Accepts 16-bit ("180F"), 32-bit ("0000180F") and 128-bit forms.
    private static func parseUUID(_ token: String) -> CBUUID? {
        let stripped = token
            .replacingOccurrences(of: "0x", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespaces)

        let isHyphenated128 = stripped.count == 36
            && stripped.split(separator: "-").map(\.count) == [8, 4, 4, 4, 12]

        let isBareHex = (stripped.count == 4 || stripped.count == 8 || stripped.count == 32)
            && stripped.allSatisfy(\.isHexDigit)

        guard isHyphenated128 || isBareHex else { return nil }

        if isHyphenated128 {
            guard UUID(uuidString: stripped) != nil else { return nil }
        }
        return CBUUID(string: stripped)
    }

    /// Whether a discovered peripheral's name passes the configured filter.
    func matches(peripheralName name: String?) -> Bool {
        guard let filter = deviceNameFilter else { return true }
        guard let name else { return false }
        return name.localizedCaseInsensitiveContains(filter)
    }

    /// A one-line summary for the log, so a run is self-documenting.
    var summary: String {
        var parts: [String] = []
        parts.append("name filter: \(deviceNameFilter.map { "\"\($0)\"" } ?? "none")")
        parts.append(
            "services: \(targetServiceUUIDs.isEmpty ? "all" : targetServiceUUIDs.map(\.uuidString).joined(separator: ","))"
        )
        parts.append("duration: \(Int(scanDuration))s")
        parts.append("duplicates: \(allowDuplicates ? "on" : "off")")
        return parts.joined(separator: " · ")
    }
}
