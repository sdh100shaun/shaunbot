import Foundation
import Combine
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
        self.name = peripheral.name
            ?? advertisement.localName
            ?? DiscoveredPeripheral.placeholderName(for: peripheral.identifier)
        self.rssi = rssi
        self.advertisement = advertisement
    }

    static func placeholderName(for identifier: UUID) -> String {
        "Unnamed (\(identifier.uuidString.prefix(8)))"
    }

    var hasPlaceholderName: Bool {
        name == DiscoveredPeripheral.placeholderName(for: id)
    }

    /// Every characteristic across every service, flattened.
    var allCharacteristics: [DiscoveredCharacteristic] {
        services.flatMap(\.characteristics)
    }

    /// Finds a characteristic wrapper by CoreBluetooth object identity.
    ///
    /// Matching on identity rather than UUID matters: a peripheral may legally
    /// expose several characteristics sharing one UUID, and UUID equality would
    /// route every update to whichever was discovered first.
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

    let uuid: CBUUID

    /// The live CoreBluetooth object. Replaced on rediscovery — CoreBluetooth
    /// hands out fresh instances and invalidates the old ones — which is why
    /// this is not a `let`.
    private(set) var service: CBService

    /// Snapshotted at adoption. Reading it off an invalidated `CBService`
    /// during a SwiftUI render is undefined behaviour.
    private(set) var isPrimary: Bool

    @Published var characteristics: [DiscoveredCharacteristic] = []

    var displayName: String {
        GATTRegistry.serviceName(for: uuid) ?? "Unknown Service"
    }

    init(service: CBService) {
        self.uuid = service.uuid
        self.service = service
        self.isPrimary = service.isPrimary
    }

    /// Rebinds this wrapper to a freshly discovered CoreBluetooth object,
    /// preserving the characteristic wrappers and their capture history.
    func adopt(_ cbService: CBService) {
        service = cbService
        isPrimary = cbService.isPrimary
    }
}

// MARK: - DiscoveredCharacteristic

@MainActor
final class DiscoveredCharacteristic: Identifiable, ObservableObject {
    /// Process-unique identity — see the note on `DiscoveredService.id`.
    let id = UUID()

    let uuid: CBUUID

    /// The peripheral that owns this characteristic, so operations don't need
    /// to search every known peripheral to find it.
    let peripheralID: UUID

    /// The live CoreBluetooth object — replaced on rediscovery.
    private(set) var characteristic: CBCharacteristic

    /// Snapshotted at adoption rather than read live. A view may still hold
    /// this wrapper after a disconnect (a presented write sheet, say), and
    /// dereferencing an invalidated `CBCharacteristic` is undefined.
    private(set) var properties: CBCharacteristicProperties

    @Published var valueHistory: [BLEValueSnapshot] = []
    @Published var isNotifying: Bool

    /// Caps retained history so a chatty notify characteristic can't grow
    /// without bound during a long capture session.
    private let historyLimit = 100

    var displayName: String {
        GATTRegistry.characteristicName(for: uuid) ?? "Unknown Characteristic"
    }

    var lastValue: BLEValueSnapshot? { valueHistory.last }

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

    /// Whether a write to this characteristic can be acknowledged.
    var supportsWriteWithResponse: Bool { properties.contains(.write) }

    init(characteristic: CBCharacteristic, peripheralID: UUID) {
        self.uuid = characteristic.uuid
        self.peripheralID = peripheralID
        self.characteristic = characteristic
        self.properties = characteristic.properties
        self.isNotifying = characteristic.isNotifying
    }

    /// Rebinds to a freshly discovered object, keeping `valueHistory` intact.
    func adopt(_ cbCharacteristic: CBCharacteristic) {
        characteristic = cbCharacteristic
        properties = cbCharacteristic.properties
        isNotifying = cbCharacteristic.isNotifying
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
        "\(timestamp.formatted(.iso8601))\t\(levelTag)\t\(message)"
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
}

// MARK: - CBCharacteristicProperties

extension CBCharacteristicProperties {
    var descriptions: [String] {
        var result: [String] = []
        if contains(.broadcast)                  { result.append("Broadcast") }
        if contains(.read)                       { result.append("Read") }
        if contains(.writeWithoutResponse)       { result.append("WriteNoRsp") }
        if contains(.write)                      { result.append("Write") }
        if contains(.notify)                     { result.append("Notify") }
        if contains(.indicate)                   { result.append("Indicate") }
        if contains(.authenticatedSignedWrites)  { result.append("SignedWrite") }
        if contains(.extendedProperties)         { result.append("ExtProps") }
        if contains(.notifyEncryptionRequired)   { result.append("NotifyEnc") }
        if contains(.indicateEncryptionRequired) { result.append("IndicateEnc") }
        return result
    }
}
