import Foundation
import CoreBluetooth

/// Central coordinator for all CoreBluetooth work.
///
/// ## Threading
///
/// The `CBCentralManager` is created with `queue: .main`, so every delegate
/// callback is already delivered on the main thread. The delegate methods are
/// therefore marked `nonisolated` (to satisfy the non-isolated protocol
/// requirements) and immediately re-enter the main actor with
/// `MainActor.assumeIsolated`, which is a *synchronous* assertion rather than
/// an async hop.
///
/// That distinction is load-bearing. Hopping with `Task { @MainActor in … }`
/// would defer the body past the end of the callback, and CoreBluetooth
/// reuses its objects: by the time a deferred block ran, `characteristic.value`
/// could already hold the *next* notification's bytes, and two callbacks could
/// be reordered. Reading synchronously inside the callback avoids both.
@MainActor
final class BLEManager: NSObject, ObservableObject {

    // MARK: - Published state

    @Published private(set) var scanState: ScanState = .initialising
    @Published private(set) var peripherals: [DiscoveredPeripheral] = []
    @Published private(set) var connectedPeripheral: DiscoveredPeripheral?
    @Published private(set) var log: [BLELogEntry] = []

    // MARK: - Types

    enum ScanState: Equatable {
        case initialising
        case idle
        case scanning
        case unavailable(String)

        var isScanning: Bool { self == .scanning }

        var canScan: Bool {
            switch self {
            case .idle, .scanning: return true
            case .initialising, .unavailable: return false
            }
        }
    }

    // MARK: - Private state

    private var central: CBCentralManager!
    private let configuration: BLEConfiguration
    private var scanTimeoutTask: Task<Void, Never>?

    /// CBPeripheral.identifier → our wrapper.
    private var peripheralsByID: [UUID: DiscoveredPeripheral] = [:]

    /// Caps the log so a long capture session can't exhaust memory.
    private let logLimit = 2_000

    // MARK: - Init

    init(configuration: BLEConfiguration = BLEConfiguration()) {
        self.configuration = configuration
        super.init()

        appendLog("Configuration — \(configuration.summary)")
        for bad in configuration.invalidServiceUUIDStrings {
            appendLog("Ignoring malformed service UUID in Info.plist: '\(bad)'", level: .warning)
        }

        central = CBCentralManager(delegate: self, queue: .main)
    }

    // No `deinit` cleanup is needed for `scanTimeoutTask`: it captures `self`
    // weakly, so it neither keeps this object alive nor touches it after
    // teardown. (A `deinit` is `nonisolated`, so reaching an actor-isolated
    // stored property from one is a concurrency error anyway.)

    // MARK: - Scanning

    func startScan() {
        guard central.state == .poweredOn else {
            appendLog("Cannot scan: Bluetooth is not powered on.", level: .warning)
            return
        }

        // Keep anything we're connected to; drop the rest. Clearing the map
        // wholesale would orphan the connected peripheral's wrapper, and its
        // delegate callbacks would then find nothing to update.
        let retained = peripherals.filter { $0.connectionState != .disconnected }
        peripherals = retained
        peripheralsByID = Dictionary(
            uniqueKeysWithValues: retained.map { ($0.id, $0) }
        )

        scanState = .scanning
        appendLog("Scan started (\(Int(configuration.scanDuration))s).")

        central.scanForPeripherals(
            withServices: configuration.targetServiceUUIDs.isEmpty
                ? nil
                : configuration.targetServiceUUIDs,
            options: [
                CBCentralManagerScanOptionAllowDuplicatesKey: configuration.allowDuplicates
            ]
        )

        scanTimeoutTask?.cancel()
        let duration = configuration.scanDuration
        scanTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            self?.stopScan(reason: "timed out")
        }
    }

    func stopScan(reason: String = "stopped") {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil

        guard scanState.isScanning else { return }
        central.stopScan()
        scanState = .idle
        appendLog("Scan \(reason). \(peripherals.count) peripheral(s) known.")
    }

    // MARK: - Connection

    func connect(to discovered: DiscoveredPeripheral) {
        guard discovered.connectionState == .disconnected else { return }
        discovered.connectionState = .connecting
        appendLog("Connecting to \(discovered.name)…")
        central.connect(discovered.peripheral, options: nil)
    }

    func disconnect(from discovered: DiscoveredPeripheral) {
        guard discovered.connectionState != .disconnected else { return }
        appendLog("Disconnecting from \(discovered.name)…")
        central.cancelPeripheralConnection(discovered.peripheral)
    }

    func toggleConnection(for discovered: DiscoveredPeripheral) {
        if discovered.connectionState == .disconnected {
            connect(to: discovered)
        } else {
            disconnect(from: discovered)
        }
    }

    // MARK: - Characteristic operations

    func read(_ wrapper: DiscoveredCharacteristic) {
        guard let peripheral = owningPeripheral(of: wrapper) else { return }
        guard wrapper.isReadable else {
            appendLog("\(wrapper.displayName) is not readable.", level: .warning)
            return
        }
        peripheral.peripheral.readValue(for: wrapper.characteristic)
    }

    func setNotify(_ enabled: Bool, for wrapper: DiscoveredCharacteristic) {
        guard let peripheral = owningPeripheral(of: wrapper) else { return }
        guard wrapper.isSubscribable else {
            appendLog("\(wrapper.displayName) does not support notifications.", level: .warning)
            return
        }
        peripheral.peripheral.setNotifyValue(enabled, for: wrapper.characteristic)
    }

    /// Writes raw bytes to a characteristic.
    ///
    /// The payload always comes from the caller — nothing device-specific is
    /// embedded here.
    func write(
        bytes: [UInt8],
        to wrapper: DiscoveredCharacteristic,
        withResponse: Bool = true
    ) {
        guard let peripheral = owningPeripheral(of: wrapper) else { return }
        guard wrapper.isWritable else {
            appendLog("\(wrapper.displayName) is not writable.", level: .warning)
            return
        }

        // Fall back to the type the characteristic actually supports.
        let type: CBCharacteristicWriteType
        if withResponse, wrapper.properties.contains(.write) {
            type = .withResponse
        } else if wrapper.properties.contains(.writeWithoutResponse) {
            type = .withoutResponse
            if withResponse {
                appendLog(
                    "\(wrapper.displayName) only supports write-without-response; sending that instead.",
                    level: .warning
                )
            }
        } else {
            type = .withResponse
        }

        let data = Data(bytes)
        let limit = peripheral.peripheral.maximumWriteValueLength(for: type)
        if data.count > limit {
            appendLog(
                "Payload is \(data.count) bytes but the negotiated limit for this write type is \(limit).",
                level: .warning
            )
        }

        peripheral.peripheral.writeValue(data, for: wrapper.characteristic, type: type)
        wrapper.record(data, direction: .outbound)
        appendLog(
            "TX \(wrapper.uuid.uuidString) [\(HexFormatter.spaced(data))]",
            level: .outbound
        )
    }

    // MARK: - Log

    func clearLog() {
        log.removeAll()
        appendLog("Log cleared.")
    }

    /// The whole log as tab-separated lines, for export or diffing.
    func exportedLog() -> String {
        log.map(\.exportLine).joined(separator: "\n")
    }

    /// Writes the log to a file and returns its URL.
    ///
    /// Lands in the app's Documents directory, so no device identifiers leave
    /// the sandbox unless the user shares the file deliberately.
    func writeLogToDocuments() throws -> URL {
        let directory = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let stamp = Int(Date.now.timeIntervalSince1970)
        let url = directory.appendingPathComponent("ble-capture-\(stamp).tsv")
        let header = "# timestamp\tlevel\tmessage\n"
        try (header + exportedLog()).write(to: url, atomically: true, encoding: .utf8)
        appendLog("Log written to \(url.lastPathComponent).")
        return url
    }

    // MARK: - Helpers

    private func appendLog(_ message: String, level: BLELogEntry.Level = .info) {
        log.append(BLELogEntry(message, level: level))
        if log.count > logLimit {
            log.removeFirst(log.count - logLimit)
        }
    }

    /// The connected peripheral that owns a characteristic wrapper, if any.
    private func owningPeripheral(
        of wrapper: DiscoveredCharacteristic
    ) -> DiscoveredPeripheral? {
        guard let peripheral = peripheralsByID.values.first(where: { candidate in
            candidate.allCharacteristics.contains { $0 === wrapper }
        }) else {
            appendLog("No peripheral owns \(wrapper.displayName).", level: .error)
            return nil
        }
        guard peripheral.connectionState.isConnected else {
            appendLog("\(peripheral.name) is not connected.", level: .warning)
            return nil
        }
        return peripheral
    }
}

// MARK: - CBCentralManagerDelegate

extension BLEManager: CBCentralManagerDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn:
                scanState = .idle
                appendLog("Bluetooth ready.")
            case .poweredOff:
                scanState = .unavailable("Bluetooth is turned off.")
                appendLog("Bluetooth turned off.", level: .warning)
                handleRadioLoss()
            case .unauthorized:
                scanState = .unavailable("This app is not authorised to use Bluetooth.")
                appendLog("Bluetooth permission denied.", level: .error)
            case .unsupported:
                scanState = .unavailable("Bluetooth LE is not supported on this device.")
                appendLog("Bluetooth LE unsupported.", level: .error)
            case .resetting:
                scanState = .unavailable("Bluetooth is restarting…")
                appendLog("Bluetooth is resetting.", level: .warning)
                handleRadioLoss()
            case .unknown:
                scanState = .initialising
            @unknown default:
                scanState = .initialising
            }
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        // Snapshot the advertisement synchronously: the dictionary is only
        // valid for the duration of this callback.
        let snapshot = AdvertisementSnapshot(advertisementData)
        let rssiValue = RSSI.intValue
        let gapName = peripheral.name

        MainActor.assumeIsolated {
            if let existing = peripheralsByID[peripheral.identifier] {
                // With duplicate discoveries enabled this fires on every
                // advertisement, keeping RSSI and manufacturer data live.
                existing.rssi = rssiValue
                existing.advertisement = snapshot
                if let gapName, existing.name != gapName {
                    existing.name = gapName
                }
                return
            }

            guard configuration.matches(peripheralName: gapName ?? snapshot.localName) else {
                return
            }

            let discovered = DiscoveredPeripheral(
                peripheral: peripheral,
                rssi: rssiValue,
                advertisement: snapshot
            )
            peripheralsByID[discovered.id] = discovered
            peripherals.append(discovered)
            appendLog("Discovered \(discovered.name) at \(rssiValue) dBm.")
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didConnect peripheral: CBPeripheral
    ) {
        MainActor.assumeIsolated {
            guard let discovered = peripheralsByID[peripheral.identifier] else { return }
            discovered.connectionState = .connected
            connectedPeripheral = discovered
            peripheral.delegate = self
            appendLog("Connected to \(discovered.name). Discovering services…")
            peripheral.discoverServices(configuration.targetServiceUUIDs.isEmpty
                ? nil
                : configuration.targetServiceUUIDs)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        let reason = error?.localizedDescription ?? "unknown error"
        MainActor.assumeIsolated {
            let discovered = peripheralsByID[peripheral.identifier]
            discovered?.connectionState = .disconnected
            let name = discovered?.name ?? peripheral.identifier.uuidString
            appendLog("Failed to connect to \(name): \(reason)", level: .error)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        let reason = error?.localizedDescription
        MainActor.assumeIsolated {
            guard let discovered = peripheralsByID[peripheral.identifier] else { return }
            discovered.connectionState = .disconnected

            // CoreBluetooth invalidates the service/characteristic objects on
            // disconnect, so drop the wrappers rather than let the UI hold
            // references that can no longer be used.
            discovered.services.removeAll()

            if connectedPeripheral?.id == discovered.id {
                connectedPeripheral = nil
            }

            if let reason {
                appendLog("Disconnected from \(discovered.name): \(reason)", level: .warning)
            } else {
                appendLog("Disconnected from \(discovered.name).")
            }
        }
    }

    /// Clears connection state when the radio goes away underneath us —
    /// CoreBluetooth does not send disconnect callbacks in that case.
    private func handleRadioLoss() {
        for peripheral in peripherals where peripheral.connectionState != .disconnected {
            peripheral.connectionState = .disconnected
            peripheral.services.removeAll()
        }
        connectedPeripheral = nil
        if scanState.isScanning {
            scanTimeoutTask?.cancel()
            scanTimeoutTask = nil
        }
    }
}

// MARK: - CBPeripheralDelegate

extension BLEManager: CBPeripheralDelegate {

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverServices error: Error?
    ) {
        // Read `peripheral.services` synchronously — it is mutated by
        // CoreBluetooth as discovery proceeds.
        let services = peripheral.services ?? []
        let reason = error?.localizedDescription

        MainActor.assumeIsolated {
            guard let discovered = peripheralsByID[peripheral.identifier] else { return }

            if let reason {
                appendLog("Service discovery failed: \(reason)", level: .error)
                return
            }

            discovered.services = services.map(DiscoveredService.init(service:))
            appendLog("Found \(services.count) service(s) on \(discovered.name).")

            for service in services {
                peripheral.discoverCharacteristics(nil, for: service)
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        let characteristics = service.characteristics ?? []
        let reason = error?.localizedDescription

        MainActor.assumeIsolated {
            guard let discovered = peripheralsByID[peripheral.identifier],
                  // Identity, not UUID: duplicate service UUIDs are legal.
                  let wrapper = discovered.service(for: service)
            else { return }

            if let reason {
                appendLog(
                    "Characteristic discovery failed for \(wrapper.displayName): \(reason)",
                    level: .error
                )
                return
            }

            wrapper.characteristics = characteristics.map(
                DiscoveredCharacteristic.init(characteristic:)
            )
            appendLog(
                "\(wrapper.displayName) (\(wrapper.uuid.uuidString)): \(characteristics.count) characteristic(s)."
            )

            guard configuration.autoSubscribe else { return }
            for characteristic in characteristics {
                let properties = characteristic.properties
                if properties.contains(.notify) || properties.contains(.indicate) {
                    peripheral.setNotifyValue(true, for: characteristic)
                }
                if properties.contains(.read) {
                    peripheral.readValue(for: characteristic)
                }
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        // Critical: copy the bytes now. CoreBluetooth reuses the
        // characteristic object, so deferring this read would race the next
        // notification and could report the wrong payload.
        let value = characteristic.value
        let uuidString = characteristic.uuid.uuidString
        let reason = error?.localizedDescription

        MainActor.assumeIsolated {
            if let reason {
                appendLog("Read failed on \(uuidString): \(reason)", level: .error)
                return
            }
            guard let value else { return }

            peripheralsByID[peripheral.identifier]?
                .characteristic(for: characteristic)?
                .record(value, direction: .inbound)

            appendLog(
                "RX \(uuidString) [\(HexFormatter.spaced(value))] (\(value.count)B)",
                level: .inbound
            )
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let uuidString = characteristic.uuid.uuidString
        guard let reason = error?.localizedDescription else { return }
        MainActor.assumeIsolated {
            appendLog("Write failed on \(uuidString): \(reason)", level: .error)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let isNotifying = characteristic.isNotifying
        let uuidString = characteristic.uuid.uuidString
        let reason = error?.localizedDescription

        MainActor.assumeIsolated {
            let wrapper = peripheralsByID[peripheral.identifier]?
                .characteristic(for: characteristic)

            if let reason {
                appendLog("Could not change notifications on \(uuidString): \(reason)",
                          level: .error)
                return
            }

            wrapper?.isNotifying = isNotifying
            appendLog("Notifications \(isNotifying ? "on" : "off") for \(uuidString).")
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didModifyServices invalidatedServices: [CBService]
    ) {
        MainActor.assumeIsolated {
            guard let discovered = peripheralsByID[peripheral.identifier] else { return }
            appendLog(
                "\(invalidatedServices.count) service(s) invalidated on \(discovered.name); rediscovering.",
                level: .warning
            )
            // Drop the invalidated wrappers by identity, then rediscover.
            let stale = Set(invalidatedServices.map(ObjectIdentifier.init))
            discovered.services.removeAll { stale.contains(ObjectIdentifier($0.service)) }
            peripheral.discoverServices(nil)
        }
    }
}
