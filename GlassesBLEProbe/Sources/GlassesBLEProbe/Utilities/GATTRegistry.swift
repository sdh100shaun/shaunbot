import Foundation
import CoreBluetooth

/// Look-up table of well-known GATT service and characteristic UUIDs.
/// Source: https://www.bluetooth.com/specifications/assigned-numbers/
enum GATTRegistry {

    // MARK: - Services

    private static let serviceNames: [String: String] = [
        "1800": "Generic Access",
        "1801": "Generic Attribute",
        "1802": "Immediate Alert",
        "1803": "Link Loss",
        "1804": "Tx Power",
        "1805": "Current Time",
        "180A": "Device Information",
        "180D": "Heart Rate",
        "180F": "Battery",
        "1810": "Blood Pressure",
        "1816": "Cycling Speed & Cadence",
        "1818": "Cycling Power",
        "1819": "Location & Navigation",
        "181C": "User Data",
        "FE59": "Nordic DFU",       // Nordic Semiconductor OTA
    ]

    // MARK: - Characteristics

    private static let characteristicNames: [String: String] = [
        "2A00": "Device Name",
        "2A01": "Appearance",
        "2A02": "Peripheral Privacy Flag",
        "2A03": "Reconnection Address",
        "2A04": "Peripheral Preferred Connection Parameters",
        "2A05": "Service Changed",
        "2A06": "Alert Level",
        "2A07": "Tx Power Level",
        "2A08": "Date Time",
        "2A19": "Battery Level",
        "2A1C": "Temperature Measurement",
        "2A24": "Model Number String",
        "2A25": "Serial Number String",
        "2A26": "Firmware Revision String",
        "2A27": "Hardware Revision String",
        "2A28": "Software Revision String",
        "2A29": "Manufacturer Name String",
        "2A2A": "IEEE 11073-20601 Regulatory Cert",
        "2A37": "Heart Rate Measurement",
        "2A38": "Body Sensor Location",
        "2A39": "Heart Rate Control Point",
        "2A3F": "Alert Status",
        "2A46": "New Alert",
        "2A4D": "Report",
        "2A56": "Digital",
        "2A57": "Digital Output",
        "2A58": "Analog",
        "2A5C": "CSC Measurement",
        "2A5D": "CSC Feature",
        "2A63": "Cycling Power Measurement",
        "2A67": "Location & Speed",
        "2A6D": "Pressure",
        "2A6E": "Temperature",
        "2A6F": "Humidity",
        "2A98": "Weight",
        "2AA6": "Central Address Resolution",
        "2B29": "Client Supported Features",
        "2B2A": "Database Hash",
    ]

    // MARK: - Public API

    static func serviceName(for uuid: CBUUID) -> String? {
        let key = uuid.uuidString.uppercased()
        return serviceNames[key]
    }

    static func characteristicName(for uuid: CBUUID) -> String? {
        let key = uuid.uuidString.uppercased()
        return characteristicNames[key]
    }
}
