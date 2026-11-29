import Foundation
import CoreBluetooth

/// A `Sendable` snapshot of a peripheral's advertisement packet.
///
/// CoreBluetooth hands advertisement data over as `[String: Any]`, which is
/// neither `Sendable` nor convenient to display. This flattens the fields we
/// care about for protocol work — notably `manufacturerData`, which is where
/// vendors usually put proprietary state.
struct AdvertisementSnapshot: Sendable, Equatable {

    /// `CBAdvertisementDataLocalNameKey`
    var localName: String?

    /// First two bytes of `CBAdvertisementDataManufacturerDataKey`, which the
    /// Bluetooth spec defines as a little-endian Company Identifier.
    var companyIdentifier: UInt16?

    /// `CBAdvertisementDataManufacturerDataKey` with the company ID stripped.
    var manufacturerPayload: Data?

    /// `CBAdvertisementDataServiceUUIDsKey` + overflow/solicited lists.
    var serviceUUIDs: [String] = []

    /// `CBAdvertisementDataServiceDataKey`, keyed by service UUID string.
    var serviceData: [String: Data] = [:]

    /// `CBAdvertisementDataTxPowerLevelKey`
    var txPowerLevel: Int?

    /// `CBAdvertisementDataIsConnectable`
    var isConnectable: Bool?

    // MARK: - Init

    init(_ advertisementData: [String: Any]) {
        localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String

        if let raw = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data {
            if raw.count >= 2 {
                // Company Identifier is little-endian in the first two octets.
                companyIdentifier = UInt16(raw[raw.startIndex])
                    | (UInt16(raw[raw.index(after: raw.startIndex)]) << 8)
                manufacturerPayload = Data(raw.dropFirst(2))
            } else {
                manufacturerPayload = raw
            }
        }

        var uuids: [CBUUID] = []
        for key in [
            CBAdvertisementDataServiceUUIDsKey,
            CBAdvertisementDataOverflowServiceUUIDsKey,
            CBAdvertisementDataSolicitedServiceUUIDsKey,
        ] {
            if let list = advertisementData[key] as? [CBUUID] {
                uuids.append(contentsOf: list)
            }
        }
        serviceUUIDs = uuids.map(\.uuidString)

        if let raw = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data] {
            // `uniquingKeysWith:` rather than `uniqueKeysWithValues:` — these
            // keys come from the peripheral, and the latter traps on a
            // duplicate, which would let a buggy device crash the app.
            serviceData = Dictionary(
                raw.map { ($0.key.uuidString, $0.value) },
                uniquingKeysWith: { $1 }
            )
        }

        // Bridged NSNumber — read via NSNumber so an Int-typed plist/CB value
        // doesn't fail an `as? Int` bridge.
        txPowerLevel = (advertisementData[CBAdvertisementDataTxPowerLevelKey] as? NSNumber)?.intValue
        isConnectable = (advertisementData[CBAdvertisementDataIsConnectable] as? NSNumber)?.boolValue
    }

    // MARK: - Display

    /// Non-empty, human-readable rows for the detail view.
    var displayRows: [(label: String, value: String)] {
        var rows: [(String, String)] = []

        if let localName {
            rows.append(("Local Name", localName))
        }
        if let companyIdentifier {
            let hex = String(format: "0x%04X", companyIdentifier)
            let known = CompanyRegistry.name(for: companyIdentifier)
            rows.append(("Company ID", known.map { "\(hex) — \($0)" } ?? hex))
        }
        if let manufacturerPayload, !manufacturerPayload.isEmpty {
            rows.append(("Manufacturer Data", HexFormatter.spaced(manufacturerPayload)))
        }
        if !serviceUUIDs.isEmpty {
            rows.append(("Advertised Services", serviceUUIDs.joined(separator: ", ")))
        }
        for (uuid, data) in serviceData.sorted(by: { $0.key < $1.key }) {
            rows.append(("Service Data \(uuid)", HexFormatter.spaced(data)))
        }
        if let txPowerLevel {
            rows.append(("Tx Power", "\(txPowerLevel) dBm"))
        }
        if let isConnectable {
            rows.append(("Connectable", isConnectable ? "Yes" : "No"))
        }
        return rows
    }
}

// MARK: - CompanyRegistry

/// A deliberately small set of Bluetooth SIG company identifiers.
///
/// The full list lives at
/// https://bluetooth.com/specifications/assigned-numbers/ — this covers only
/// the vendors common enough to be worth naming inline.
enum CompanyRegistry {
    private static let names: [UInt16: String] = [
        0x0006: "Microsoft",
        0x004C: "Apple",
        0x0059: "Nordic Semiconductor",
        0x0075: "Samsung Electronics",
        0x00E0: "Google",
        0x02E5: "Espressif",
    ]

    static func name(for identifier: UInt16) -> String? {
        names[identifier]
    }
}
