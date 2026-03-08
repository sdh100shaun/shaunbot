import Foundation
import CoreBluetooth
import Combine

/// Central coordinator for all CoreBluetooth operations.
///
/// Responsibilities:
///  - Scanning for peripherals (filtered via `BLEConfiguration`)
///  - Connecting / disconnecting
///  - Discovering services and characteristics
///  - Reading, writing, and subscribing to notifications
///  - Emitting structured log entries for the UI
@MainActor
final class BLEManager: NSObject, ObservableObject {

    // MARK: - Published state

    @Published private(set) var scanState: ScanState = .idle
    @Published private(set) var peripherals: [DiscoveredPeripheral] = []
    @Published private(set) var connectedPeripheral: DiscoveredPeripheral?
    @Published private(set) var log: [BLELogEntry] = []

    // MARK: - Types

    enum ScanState: Equatable {
        case idle
        case bluetoothUnavailable(String)
        case scanning
        case stopped
    }

    // MARK: - Private

    private var central: CBCentralManager!
    private let configuration: BLEConfiguration
    private var scanTimer: Timer?

    /// Maps CBPeripheral identifier → our wrapper so we can update it on callbacks.
    private var peripheralMap: [UUID: DiscoveredPeripheral] = [:]

    // MARK: - Init

    init(configuration: BLEConfiguration = BLEConfiguration()) {
        self.configuration = configuration
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Public API

    func startScan() {
        guard central.state == .poweredOn else {
            appendLog("Cannot scan: Bluetooth is not powered on.", level: .warning)
            return
        }
        peripherals.removeAll()
        peripheralMap.removeAll()
        scanState = .scanning
        appendLog("Scanning started (duration: \(Int(configuration.scanDuration)) s).")

        let serviceUUIDs: [CBUUID]? = configuration.targetServiceUUIDStrings.isEmpty
            ? nil
            : configuration.targetServiceUUIDStrings.map { CBUUID(string: $0) }

        central.scanForPeripherals(withServices: serviceUUIDs, options: [
            CBCentralManagerScanOptionAllowDuplicatesKey: false
        ])

        scanTimer = Timer.scheduledTimer(
            withTimeInterval: configuration.scanDuration,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor in self?.stopScan() }
        }
    }

    func stopScan() {
        central.stopScan()
        scanTimer?.invalidate()
        scanTimer = nil
        scanState = .stopped
        appendLog("Scan stopped. \(peripherals.count) peripheral(s) found.")
    }

    func connect(to discovered: DiscoveredPeripheral) {
        appendLog("Connecting to \(discovered.name)…")
        central.connect(discovered.peripheral, options: nil)
    }

    func disconnect(from discovered: DiscoveredPeripheral) {
        appendLog("Disconnecting from \(discovered.name)…")
        central.cancelPeripheralConnection(discovered.peripheral)
    }

    /// Write bytes to a characteristic.
    /// - Parameters:
    ///   - bytes: Raw payload — callers construct this; nothing is hardcoded here.
    ///   - characteristic: The target characteristic.
    ///   - withResponse: Use `.withResponse` when `true`, otherwise `.withoutResponse`.
    func write(bytes: [UInt8],
               to characteristic: DiscoveredCharacteristic,
               withResponse: Bool = true) {
        guard let connected = connectedPeripheral else {
            appendLog("Write failed: no connected peripheral.", level: .warning)
            return
        }
        let data = Data(bytes)
        let type: CBCharacteristicWriteType = withResponse ? .withResponse : .withoutResponse
        connected.peripheral.writeValue(data, for: characteristic.characteristic, type: type)
        appendLog(
            "→ Write [\(data.map { String(format: "%02X", $0) }.joined(separator: " "))]" +
            " to \(characteristic.displayName)",
            level: .data
        )
    }

    func clearLog() {
        log.removeAll()
    }

    // MARK: - Helpers

    private func appendLog(_ message: String, level: BLELogEntry.Level = .info) {
        log.append(BLELogEntry(message, level: level))
        // Prevent unbounded growth
        if log.count > 500 { log.removeFirst() }
    }
}

// MARK: - CBCentralManagerDelegate

extension BLEManager: CBCentralManagerDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn:
                scanState = .idle
                appendLog("Bluetooth powered on.")
            case .poweredOff:
                scanState = .bluetoothUnavailable("Bluetooth is powered off.")
                appendLog("Bluetooth powered off.", level: .warning)
            case .unauthorized:
                scanState = .bluetoothUnavailable("Bluetooth access not authorized.")
                appendLog("Bluetooth not authorized.", level: .error)
            case .unsupported:
                scanState = .bluetoothUnavailable("Bluetooth LE is not supported on this device.")
                appendLog("Bluetooth LE unsupported.", level: .error)
            case .resetting:
                appendLog("Bluetooth is resetting…", level: .warning)
            case .unknown:
                appendLog("Bluetooth state unknown.")
            @unknown default:
                break
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        Task { @MainActor in
            if let existing = peripheralMap[peripheral.identifier] {
                existing.rssi = RSSI.intValue
                return
            }
            guard configuration.matches(peripheralName: peripheral.name) else { return }

            let discovered = DiscoveredPeripheral(
                peripheral: peripheral,
                rssi: RSSI.intValue,
                advertisementData: advertisementData
            )
            peripheralMap[peripheral.identifier] = discovered
            peripherals.append(discovered)
            appendLog("Discovered: \(discovered.name) (RSSI \(RSSI))")
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didConnect peripheral: CBPeripheral
    ) {
        Task { @MainActor in
            guard let discovered = peripheralMap[peripheral.identifier] else { return }
            discovered.isConnected = true
            connectedPeripheral = discovered
            peripheral.delegate = self
            appendLog("Connected to \(discovered.name). Discovering services…")
            peripheral.discoverServices(nil)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            guard let discovered = peripheralMap[peripheral.identifier] else { return }
            discovered.isConnected = false
            if connectedPeripheral?.id == peripheral.identifier {
                connectedPeripheral = nil
            }
            if let error {
                appendLog("Disconnected from \(discovered.name): \(error.localizedDescription)",
                          level: .warning)
            } else {
                appendLog("Disconnected from \(discovered.name).")
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            let name = peripheralMap[peripheral.identifier]?.name ?? peripheral.identifier.uuidString
            appendLog("Failed to connect to \(name): \(error?.localizedDescription ?? "unknown error")",
                      level: .error)
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BLEManager: CBPeripheralDelegate {

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverServices error: Error?
    ) {
        Task { @MainActor in
            guard let discovered = peripheralMap[peripheral.identifier] else { return }
            if let error {
                appendLog("Service discovery error: \(error.localizedDescription)", level: .error)
                return
            }
            let services = peripheral.services ?? []
            discovered.services = services.map { DiscoveredService(service: $0) }
            appendLog("Found \(services.count) service(s) on \(discovered.name).")
            services.forEach { peripheral.discoverCharacteristics(nil, for: $0) }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        Task { @MainActor in
            guard let discovered = peripheralMap[peripheral.identifier],
                  let serviceWrapper = discovered.services.first(where: { $0.id == service.uuid })
            else { return }

            if let error {
                appendLog("Characteristic discovery error: \(error.localizedDescription)",
                          level: .error)
                return
            }

            let characteristics = service.characteristics ?? []
            serviceWrapper.characteristics = characteristics.map {
                DiscoveredCharacteristic(characteristic: $0)
            }

            appendLog(
                "Service \(serviceWrapper.displayName): \(characteristics.count) characteristic(s)."
            )

            characteristics.forEach { char in
                if char.properties.contains(.notify) || char.properties.contains(.indicate) {
                    peripheral.setNotifyValue(true, for: char)
                }
                if char.properties.contains(.read) {
                    peripheral.readValue(for: char)
                }
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        Task { @MainActor in
            guard let data = characteristic.value else { return }

            // Find the characteristic wrapper and record the snapshot
            peripheralMap[peripheral.identifier]?.services
                .flatMap { $0.characteristics }
                .first { $0.id == characteristic.uuid }?
                .record(value: data)

            let hex = data.map { String(format: "%02X", $0) }.joined(separator: " ")
            appendLog("← \(characteristic.uuid) [\(hex)]", level: .data)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        Task { @MainActor in
            if let error {
                appendLog("Write error on \(characteristic.uuid): \(error.localizedDescription)",
                          level: .error)
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        Task { @MainActor in
            if let error {
                appendLog(
                    "Notification subscription error on \(characteristic.uuid): \(error.localizedDescription)",
                    level: .error
                )
                return
            }
            let state = characteristic.isNotifying ? "enabled" : "disabled"
            appendLog("Notifications \(state) for \(characteristic.uuid).")
        }
    }
}
