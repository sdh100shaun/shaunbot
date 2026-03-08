import Foundation

/// Runtime configuration for the BLE probe.
///
/// All values are loaded from the app's Info.plist so that nothing
/// sensitive (device names, UUIDs) is baked into source code.
///
/// Add the following keys to your Info.plist (or a local Config.xcconfig
/// that is git-ignored):
///
///   BLEDeviceNameFilter   – substring to match against peripheral names
///   BLETargetServiceUUIDs – comma-separated CBUUID strings to filter on (optional)
///
/// If neither key is present the app will scan for *all* peripherals.
struct BLEConfiguration {

    // MARK: - Keys (match Info.plist entries)

    private enum PlistKey {
        static let deviceNameFilter   = "BLEDeviceNameFilter"
        static let targetServiceUUIDs = "BLETargetServiceUUIDs"
        static let scanDuration       = "BLEScanDurationSeconds"
    }

    // MARK: - Properties

    /// Optional substring used to filter discovered peripherals by name.
    /// Loaded from `BLEDeviceNameFilter` in Info.plist.
    let deviceNameFilter: String?

    /// Optional list of service UUID strings to pass to `scanForPeripherals`.
    /// Loaded from `BLETargetServiceUUIDs` (comma-separated) in Info.plist.
    let targetServiceUUIDStrings: [String]

    /// How long (seconds) to keep scanning before auto-stopping.
    /// Defaults to 30 s if the plist key is absent.
    let scanDuration: TimeInterval

    // MARK: - Init

    init(bundle: Bundle = .main) {
        let info = bundle.infoDictionary ?? [:]

        deviceNameFilter = info[PlistKey.deviceNameFilter] as? String

        if let raw = info[PlistKey.targetServiceUUIDs] as? String {
            targetServiceUUIDStrings = raw
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        } else {
            targetServiceUUIDStrings = []
        }

        scanDuration = (info[PlistKey.scanDuration] as? TimeInterval) ?? 30
    }

    // MARK: - Helpers

    /// Returns `true` if the given peripheral name passes the configured filter.
    func matches(peripheralName name: String?) -> Bool {
        guard let filter = deviceNameFilter, !filter.isEmpty else {
            return true // no filter → accept everything
        }
        guard let name else { return false }
        return name.localizedCaseInsensitiveContains(filter)
    }
}
