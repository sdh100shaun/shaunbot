import Foundation
import CoreBluetooth

/// Names for well-known GATT services and characteristics.
///
/// Assigned numbers: https://www.bluetooth.com/specifications/assigned-numbers/
///
/// Lookups normalise the UUID first. A peripheral may report a standard
/// 16-bit UUID in its full 128-bit form — `0000180F-0000-1000-8000-00805F9B34FB`
/// rather than `180F` — and a naive string comparison would miss it.
enum GATTRegistry {

    // MARK: - Normalisation

    /// The Bluetooth Base UUID suffix that 16-/32-bit UUIDs expand against.
    private static let baseSuffix = "-0000-1000-8000-00805F9B34FB"

    /// Reduces a UUID to its 16-bit short form where one exists.
    ///
    /// - Returns: `"180F"` for the battery service in any of its spellings,
    ///   or the full uppercased UUID string for a genuinely custom UUID.
    static func normalise(_ uuid: CBUUID) -> String {
        let text = uuid.uuidString.uppercased()

        // Already short.
        if text.count == 4 { return text }

        // 32-bit form: "0000180F"
        if text.count == 8 {
            return text.hasPrefix("0000") ? String(text.dropFirst(4)) : text
        }

        // 128-bit form built on the Bluetooth Base UUID.
        if text.count == 36, text.hasSuffix(baseSuffix) {
            let first = String(text.prefix(8))
            if first.hasPrefix("0000") {
                return String(first.dropFirst(4))
            }
            return first
        }

        return text
    }

    // MARK: - Services

    private static let serviceNames: [String: String] = [
        "1800": "Generic Access",
        "1801": "Generic Attribute",
        "1802": "Immediate Alert",
        "1803": "Link Loss",
        "1804": "Tx Power",
        "1805": "Current Time",
        "1808": "Glucose",
        "180A": "Device Information",
        "180D": "Heart Rate",
        "180F": "Battery",
        "1810": "Blood Pressure",
        "1812": "Human Interface Device",
        "1816": "Cycling Speed & Cadence",
        "1818": "Cycling Power",
        "1819": "Location & Navigation",
        "181A": "Environmental Sensing",
        "181C": "User Data",
        "1843": "Audio Input Control",
        "1844": "Volume Control",
        "1845": "Volume Offset Control",
        "184E": "Audio Stream Control",
        "FD6F": "Exposure Notification",
        "FE59": "Nordic DFU (OTA update)",

        // Vendor service with no 16-bit short form, so keyed in full. Common
        // in wearables: a generic serial pipe, and a likely place for a
        // proprietary protocol to live.
        "6E400001-B5A3-F393-E0A9-E50E24DCCA9E": "Nordic UART (NUS)",
    ]

    // MARK: - Characteristics

    private static let characteristicNames: [String: String] = [
        "2A00": "Device Name",
        "2A01": "Appearance",
        "2A02": "Peripheral Privacy Flag",
        "2A03": "Reconnection Address",
        "2A04": "Preferred Connection Parameters",
        "2A05": "Service Changed",
        "2A06": "Alert Level",
        "2A07": "Tx Power Level",
        "2A08": "Date Time",
        "2A19": "Battery Level",
        "2A1C": "Temperature Measurement",
        "2A23": "System ID",
        "2A24": "Model Number",
        "2A25": "Serial Number",
        "2A26": "Firmware Revision",
        "2A27": "Hardware Revision",
        "2A28": "Software Revision",
        "2A29": "Manufacturer Name",
        "2A2A": "IEEE 11073-20601 Regulatory Cert",
        "2A37": "Heart Rate Measurement",
        "2A38": "Body Sensor Location",
        "2A39": "Heart Rate Control Point",
        "2A3F": "Alert Status",
        "2A46": "New Alert",
        "2A4A": "HID Information",
        "2A4B": "HID Report Map",
        "2A4C": "HID Control Point",
        "2A4D": "HID Report",
        "2A4E": "HID Protocol Mode",
        "2A50": "PnP ID",
        "2A56": "Digital",
        "2A58": "Analog",
        "2A5C": "CSC Measurement",
        "2A5D": "Sensor Location",
        "2A63": "Cycling Power Measurement",
        "2A67": "Location & Speed",
        "2A6D": "Pressure",
        "2A6E": "Temperature",
        "2A6F": "Humidity",
        "2A76": "UV Index",
        "2A7E": "Aerobic Heart Rate Lower Limit",
        "2A98": "Weight",
        "2AA6": "Central Address Resolution",
        "2B29": "Client Supported Features",
        "2B2A": "Database Hash",

        // Nordic UART Service characteristics.
        "6E400002-B5A3-F393-E0A9-E50E24DCCA9E": "NUS RX (write to device)",
        "6E400003-B5A3-F393-E0A9-E50E24DCCA9E": "NUS TX (notify from device)",
    ]

    // MARK: - Lookup

    /// `normalise` already returns the uppercased full string for a
    /// vendor-defined UUID, so one lookup covers both short and 128-bit keys.
    static func serviceName(for uuid: CBUUID) -> String? {
        serviceNames[normalise(uuid)]
    }

    static func characteristicName(for uuid: CBUUID) -> String? {
        characteristicNames[normalise(uuid)]
    }

    /// Whether this UUID is a Bluetooth SIG assigned number rather than a
    /// vendor-defined one. Custom UUIDs are where a proprietary protocol
    /// lives, so they are worth calling out in the UI.
    static func isStandard(_ uuid: CBUUID) -> Bool {
        let text = uuid.uuidString.uppercased()
        return text.count == 4
            || text.count == 8
            || (text.count == 36 && text.hasSuffix(baseSuffix))
    }
}
