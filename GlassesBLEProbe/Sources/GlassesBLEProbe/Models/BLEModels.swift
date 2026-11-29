import Foundation
import CoreBluetooth

// MARK: - DiscoveredPeripheral

/// Observable wrapper around a `CBPeripheral`.
///
/// Identity is the peripheral's own `identifier`, which CoreBluetooth
/// guarantees to be stable and unique per device.
@MainActor
final class DiscoveredPeripheral: Identifiable, ObservableObject {
    let id: UUID
    let peripheral: CBPeripheral

    @Published var name: String
    @Published var rssi: Int
    @Published var advertisement: AdvertisementSnapshot
    @Published var services: [DiscoveredService] = []
    @Published var connectionState: ConnectionState = .disconnected

    enum ConnectionState: Equatable {
        case disconnected
        case connecting
        case connected

        var isConnected: Bool { self == .connected }
    }

    init(peripheral: CBPeripheral, rssi: Int, advertisement: AdvertisementSnapshot) {
        self.id = peripheral.identifier
        self.peripheral = peripheral
        // Prefer the GAP name, fall back to the advertised local name.
        self.name = peripheral.name
            ?? advertisement.localName
            ?? "Unnamed (\(peripheral.identifier.uuidString.prefix(8)))"
        self.rssi = rssi
        self.advertisement = advertisement
    }

    /// Every characteristic across every service, flattened.
    var allCharacteristics: [DiscoveredCharacteristic] {
        services.flatMap(\.characteristics)
    }

    /// Finds a characteristic wrapper by CoreBluetooth object identity.
    ///
    /// Matching on identity rather than UUID matters: a peripheral may legally
    /// expose several characteristics sharing one UUID, and UUID equality would
    /// route every update to whichever happened to be discovered first.
    func characteristic(for cbCharacteristic: CBCharacteristic) -> DiscoveredCharacteristic? {
        allCharacteristics.first { $0.characteristic === cbCharacteristic }
    }

    /// Finds a service wrapper by CoreBluetooth object identity.
    func service(for cbService: CBService) -> DiscoveredService? {
        services.first { $0.service === cbService }
    }
}

// MARK: - DiscoveredService

@MainActor
final class DiscoveredService: Identifiable, ObservableObject {
    /// A process-unique identity. Deliberately NOT the CBUUID: duplicate
    /// service UUIDs on one peripheral are legal, and a repeated `id` makes
    /// SwiftUI's `ForEach` misbehave.
    let id = UUID()

    let service: CBService
    let uuid: CBUUID

    @Published var characteristics: [DiscoveredCharacteristic] = []

    var displayName: String {
        GATTRegistry.serviceName(for: uuid) ?? "Unknown Service"
    }

    var isPrimary: Bool { service.isPrimary }

    init(service: CBService) {
        self.service = service
        self.uuid = service.uuid
    }
}

// MARK: - DiscoveredCharacteristic

@MainActor
final class DiscoveredCharacteristic: Identifiable, ObservableObject {
    /// Process-unique identity — see the note on `DiscoveredService.id`.
    let id = UUID()

    let characteristic: CBCharacteristic
    let uuid: CBUUID

    @Published var valueHistory: [BLEValueSnapshot] = []
    @Published var isNotifying: Bool = false

    /// Caps retained history so a chatty notify characteristic can't grow
    /// without bound during a long capture session.
    private let historyLimit = 100

    var displayName: String {
        GATTRegistry.characteristicName(for: uuid) ?? "Unknown Characteristic"
    }

    var lastValue: BLEValueSnapshot? { valueHistory.last }

    var properties: CBCharacteristicProperties { characteristic.properties }

    var propertiesDescription: String {
        let list = properties.descriptions
        return list.isEmpty ? "None" : list.joined(separator: ", ")
    }

    var isReadable: Bool { properties.contains(.read) }

    var isWritable: Bool {
        properties.contains(.write) || properties.contains(.writeWithoutResponse)
    }

    var isSubscribable: Bool {
        properties.contains(.notify) || properties.contains(.indicate)
    }

    init(characteristic: CBCharacteristic) {
        self.characteristic = characteristic
        self.uuid = characteristic.uuid
        self.isNotifying = characteristic.isNotifying
    }

    func record(_ data: Data, direction: BLEValueSnapshot.Direction) {
        valueHistory.append(BLEValueSnapshot(data: data, direction: direction))
        if valueHistory.count > historyLimit {
            valueHistory.removeFirst(valueHistory.count - historyLimit)
        }
    }
}

// MARK: - BLEValueSnapshot

/// One observed value on a characteristic, with the direction it travelled.
struct BLEValueSnapshot: Identifiable, Sendable {
    enum Direction: Sendable {
        case inbound   // notification, indication or read response
        case outbound  // a write we performed

        var symbolName: String {
            switch self {
            case .inbound:  return "arrow.down"
            case .outbound: return "arrow.up"
            }
        }
    }

    let id = UUID()
    let timestamp: Date
    let data: Data
    let direction: Direction

    var hexString: String { HexFormatter.spaced(data) }
    var asciiString: String { HexFormatter.ascii(data) }
    var byteCount: Int { data.count }

    init(data: Data, direction: Direction, timestamp: Date = .now) {
        self.data = data
        self.direction = direction
        self.timestamp = timestamp
    }
}

// MARK: - BLELogEntry

struct BLELogEntry: Identifiable, Sendable {
    enum Level: Sendable {
        case info, warning, error, inbound, outbound
    }

    let id = UUID()
    let timestamp: Date
    let level: Level
    let message: String

    init(_ message: String, level: Level = .info, timestamp: Date = .now) {
        self.message = message
        self.level = level
        self.timestamp = timestamp
    }

    /// A tab-separated line suitable for export and byte-sequence diffing.
    var exportLine: String {
        let stamp = BLELogEntry.exportFormatter.string(from: timestamp)
        return "\(stamp)\t\(levelTag)\t\(message)"
    }

    private var levelTag: String {
        switch level {
        case .info:     return "INFO"
        case .warning:  return "WARN"
        case .error:    return "ERROR"
        case .inbound:  return "RX"
        case .outbound: return "TX"
        }
    }

    private static let exportFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [
            .withInternetDateTime,
            .withFractionalSeconds,
        ]
        return formatter
    }()
}

// MARK: - CBCharacteristicProperties

extension CBCharacteristicProperties {
    var descriptions: [String] {
        var result: [String] = []
        if contains(.broadcast)                 { result.append("Broadcast") }
        if contains(.read)                      { result.append("Read") }
        if contains(.writeWithoutResponse)      { result.append("WriteNoRsp") }
        if contains(.write)                     { result.append("Write") }
        if contains(.notify)                    { result.append("Notify") }
        if contains(.indicate)                  { result.append("Indicate") }
        if contains(.authenticatedSignedWrites) { result.append("SignedWrite") }
        if contains(.extendedProperties)        { result.append("ExtProps") }
        if contains(.notifyEncryptionRequired)  { result.append("NotifyEnc") }
        if contains(.indicateEncryptionRequired) { result.append("IndicateEnc") }
        return result
    }
}
