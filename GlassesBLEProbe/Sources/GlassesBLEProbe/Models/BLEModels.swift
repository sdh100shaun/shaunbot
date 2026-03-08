import Foundation
import CoreBluetooth

// MARK: - DiscoveredPeripheral

/// Lightweight, Observable wrapper around a CBPeripheral.
final class DiscoveredPeripheral: Identifiable, ObservableObject {
    let id: UUID
    let peripheral: CBPeripheral

    @Published var name: String
    @Published var rssi: Int
    @Published var advertisementData: [String: Any]
    @Published var services: [DiscoveredService] = []
    @Published var isConnected: Bool = false

    init(peripheral: CBPeripheral, rssi: Int, advertisementData: [String: Any]) {
        self.id = peripheral.identifier
        self.peripheral = peripheral
        self.name = peripheral.name ?? "Unknown (\(peripheral.identifier.uuidString.prefix(8)))"
        self.rssi = rssi
        self.advertisementData = advertisementData
    }
}

// MARK: - DiscoveredService

final class DiscoveredService: Identifiable, ObservableObject {
    let id: CBUUID
    let service: CBService
    @Published var characteristics: [DiscoveredCharacteristic] = []

    var displayName: String {
        GATTRegistry.serviceName(for: id) ?? id.uuidString
    }

    init(service: CBService) {
        self.id = service.uuid
        self.service = service
    }
}

// MARK: - DiscoveredCharacteristic

final class DiscoveredCharacteristic: Identifiable, ObservableObject {
    let id: CBUUID
    let characteristic: CBCharacteristic

    @Published var lastValue: Data?
    @Published var valueHistory: [BLEValueSnapshot] = []

    var displayName: String {
        GATTRegistry.characteristicName(for: id) ?? id.uuidString
    }

    var propertiesDescription: String {
        characteristic.properties.descriptions.joined(separator: ", ")
    }

    init(characteristic: CBCharacteristic) {
        self.id = characteristic.uuid
        self.characteristic = characteristic
    }

    func record(value: Data) {
        lastValue = value
        valueHistory.append(BLEValueSnapshot(data: value))
        // Keep history bounded
        if valueHistory.count > 200 {
            valueHistory.removeFirst()
        }
    }
}

// MARK: - BLEValueSnapshot

struct BLEValueSnapshot: Identifiable {
    let id = UUID()
    let timestamp: Date
    let data: Data

    var hexString: String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    var asciiString: String {
        String(data.map { ($0 >= 32 && $0 < 127) ? Character(UnicodeScalar($0)) : "." })
    }

    init(data: Data, timestamp: Date = .now) {
        self.data = data
        self.timestamp = timestamp
    }
}

// MARK: - BLELogEntry

struct BLELogEntry: Identifiable {
    enum Level { case info, warning, error, data }

    let id = UUID()
    let timestamp: Date
    let level: Level
    let message: String

    init(_ message: String, level: Level = .info, timestamp: Date = .now) {
        self.message = message
        self.level = level
        self.timestamp = timestamp
    }
}

// MARK: - CBCharacteristicProperties helpers

extension CBCharacteristicProperties {
    var descriptions: [String] {
        var result: [String] = []
        if contains(.broadcast)                  { result.append("Broadcast") }
        if contains(.read)                        { result.append("Read") }
        if contains(.writeWithoutResponse)        { result.append("WriteNoRsp") }
        if contains(.write)                       { result.append("Write") }
        if contains(.notify)                      { result.append("Notify") }
        if contains(.indicate)                    { result.append("Indicate") }
        if contains(.authenticatedSignedWrites)   { result.append("SignedWrite") }
        if contains(.extendedProperties)          { result.append("ExtProps") }
        if contains(.notifyEncryptionRequired)    { result.append("NotifyEnc") }
        if contains(.indicateEncryptionRequired)  { result.append("IndicateEnc") }
        return result
    }
}
