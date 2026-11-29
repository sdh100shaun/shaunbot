import Foundation
import Combine
import CoreBluetooth

/// Central coordinator for all CoreBluetooth work.
///
/// ## Threading
///
/// The `CBCentralManager` is created on `Self.delegateQueue`, which is
/// `.main`, so every delegate callback is already delivered on the main
/// thread. The delegate methods are therefore marked `nonisolated` (to satisfy
/// the non-isolated protocol requirements) and immediately re-enter the main
/// actor with `MainActor.assumeIsolated`, which is a *synchronous* assertion
/// rather than an async hop.
///
/// That distinction is load-bearing. Hopping with `Task { @MainActor in … }`
/// would defer the body past the end of the callback, and CoreBluetooth
/// reuses its objects: by the time a deferred block ran, `characteristic.value`
/// could already hold the *next* notification's bytes, and two callbacks could
/// be reordered. Reading synchronously inside the callback avoids both.
///
/// Every delegate method below copies the values it needs before entering the
/// block. If `delegateQueue` is ever changed away from `.main`, every one of
/// those `assumeIsolated` calls becomes a hard crash.
@MainActor
final class BLEManager: NSObject, ObservableObject {

    /// The queue CoreBluetooth delivers callbacks on.
    ///
    /// **Invariant:** this must stay `.main`. The `assumeIsolated` calls in the
    /// delegate conformances below depend on it.
    private static let delegateQueue: DispatchQueue = .main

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

        /// Whether a *new* scan can be started right now.
        var canStartScan: Bool { self == .idle }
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

        central = CBCentralManager(delegate: self, queue: Self.delegateQueue)
    }

    deinit {
        // `[weak self]` already stops the task from touching a dead object,
        // but cancelling avoids leaving it asleep for the rest of the scan
        // duration. A nonisolated `deinit` may access its own stored
        // properties, which is what makes this legal on a @MainActor class.
        scanTimeoutTask?.cancel()
    }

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
            retained.map { ($0.id, $0) },
            uniquingKeysWith: { $1 }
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
        // The radio can go away while rows are still on screen: peripherals
        // are kept (with their capture history) and only marked disconnected,
        // so their Connect buttons stay live. Without this guard the wrapper
        // would be marked .connecting for a request CoreBluetooth cannot
        // start, leaving the UI stuck.
        guard central.state == .poweredOn else {
            appendLog(
                "Cannot connect to \(discovered.name): Bluetooth is not powered on.",
                level: .warning
            )
            return
        }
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
        guard let owner = connectedOwner(of: wrapper) else { return }
        guard wrapper.isReadable else {
            appendLog("\(wrapper.displayName) is not readable.", level: .warning)
            return
        }
        owner.peripheral.readValue(for: wrapper.characteristic)
    }

    func setNotify(_ enabled: Bool, for wrapper: DiscoveredCharacteristic) {
        guard let owner = connectedOwner(of: wrapper) else { return }
        guard wrapper.isSubscribable else {
            appendLog("\(wrapper.displayName) does not support notifications.", level: .warning)
            return
        }
        owner.peripheral.setNotifyValue(enabled, for: wrapper.characteristic)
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
        guard let owner = connectedOwner(of: wrapper) else { return }
        guard wrapper.isWritable else {
            appendLog("\(wrapper.displayName) is not writable.", level: .warning)
            return
        }

        // Fall back to whichever write type the characteristic supports.
        let type: CBCharacteristicWriteType =
            (withResponse && wrapper.supportsWriteWithResponse) ? .withResponse
            : wrapper.properties.contains(.writeWithoutResponse) ? .withoutResponse
            : .withResponse

        let data = Data(bytes)

        // Refuse rather than warn-and-send. Over the negotiated limit
        // CoreBluetooth cannot deliver the payload intact, and recording a TX
        // for a write that was truncated or dropped corrupts the capture the
        // whole tool exists to produce. Splitting an arbitrary protocol
        // command across writes would be a guess about framing, so that is
        // left to the caller.
        let limit = owner.peripheral.maximumWriteValueLength(for: type)
        guard data.count <= limit else {
            appendLog(
                "Refusing \(data.count)-byte payload: the negotiated limit for this write type is \(limit) bytes.",
                level: .error,
                source: owner.name
            )
            return
        }

        // For write-without-response CoreBluetooth silently discards the
        // payload when its buffer is full. A scripted sweep hits this easily.
        if type == .withoutResponse, !owner.peripheral.canSendWriteWithoutResponse {
            appendLog(
                "Write buffer is full; retry when ready. Nothing was sent.",
                level: .warning,
                source: owner.name
            )
            return
        }

        owner.peripheral.writeValue(data, for: wrapper.characteristic, type: type)
        wrapper.record(data, direction: .outbound)
        appendLog(
            "TX \(wrapper.uuid.uuidString) [\(HexFormatter.spaced(data))]"
                + (type == .withResponse ? " (awaiting ack)" : " (no ack requested)"),
            level: .outbound,
            source: owner.name
        )
    }

    // MARK: - Log

    func clearLog() {
        // Deliberately silent: re-appending here would mean `log` is never
        // empty, which would leave the log controls permanently enabled.
        log.removeAll()
    }

    /// Serialises the supplied entries as tab-separated lines.
    ///
    /// Takes the entries rather than reading `log` so the caller can export
    /// exactly what the user has filtered the view down to.
    func exportedLog(_ entries: [BLELogEntry]? = nil) -> String {
        (entries ?? log).map(\.exportLine).joined(separator: "\n")
    }

    /// Writes the supplied entries to a file and returns its URL.
    ///
    /// Lands in the app's own Documents container, so nothing leaves the
    /// sandbox unless the user shares the file deliberately.
    func writeLogToDocuments(_ entries: [BLELogEntry]? = nil) throws -> URL {
        let directory = try FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        // Second resolution alone collides: two Saves in the same second
        // produced the same name, and the atomic write replaced the first
        // capture silently — exactly the snapshots you want to compare. The
        // short random suffix makes each export its own file.
        let stamp = Date.now.formatted(
            .verbatim(
                "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)",
                locale: .init(identifier: "en_US_POSIX"),
                timeZone: .current,
                calendar: .init(identifier: .gregorian)
            )
        )
        let unique = UUID().uuidString.prefix(6)
        let url = directory.appendingPathComponent("ble-capture-\(stamp)-\(unique).tsv")
        let header = "# timestamp\tlevel\tsource\tmessage\n"
        try (header + exportedLog(entries)).write(to: url, atomically: true, encoding: .utf8)
        appendLog("Log written to \(url.path).")
        return url
    }

    // MARK: - Helpers

    private func appendLog(
        _ message: String,
        level: BLELogEntry.Level = .info,
        source: String? = nil
    ) {
        log.append(BLELogEntry(message, level: level, source: source))
        if log.count > logLimit {
            log.removeFirst(log.count - logLimit)
        }
    }

    /// The connected peripheral that owns a characteristic wrapper.
    ///
    /// Uses the wrapper's recorded `peripheralID` rather than searching every
    /// known peripheral's characteristics.
    private func connectedOwner(
        of wrapper: DiscoveredCharacteristic
    ) -> DiscoveredPeripheral? {
        guard let peripheral = peripheralsByID[wrapper.peripheralID] else {
            // Ordinary after a disconnect clears the wrappers, so not an error.
            appendLog("\(wrapper.displayName) is no longer available.", level: .warning)
            return nil
        }
        guard peripheral.connectionState.isConnected else {
            appendLog("\(peripheral.name) is not connected.", level: .warning)
            return nil
        }
        // A connected peripheral is not sufficient. Between a reconnect and the
        // end of rediscovery — and after a service invalidation — the wrapper
        // still holds the previous, invalidated CoreBluetooth object.
        guard wrapper.isBound else {
            appendLog(
                "\(wrapper.displayName) is awaiting rediscovery; try again once services are listed.",
                level: .warning,
                source: peripheral.name
            )
            return nil
        }
        return peripheral
    }

    /// Rebinds freshly discovered CoreBluetooth objects onto existing wrappers
    /// where possible, so captured `valueHistory` survives rediscovery.
    ///
    /// Matched on UUID *and ordinal position*. Object identity fails across a
    /// reconnect (CoreBluetooth allocates new instances), and UUID alone fails
    /// when a peripheral exposes duplicates.
    /// Pairs freshly discovered CoreBluetooth objects with existing wrappers.
    ///
    /// Two passes, in this order:
    ///
    /// 1. **Object identity.** Within one connection — a `didModifyServices`
    ///    rediscovery, say — the surviving objects are the *same* instances,
    ///    so identity pairs them exactly.
    /// 2. **UUID and ordinal position**, among whatever is left. Across a
    ///    reconnect every identity has changed, so this is the only way to
    ///    carry capture history over.
    ///
    /// Identity must come first. With ordinal matching alone, if one of two
    /// services sharing a UUID disappears, the survivor would be paired with
    /// the *removed* one's wrapper and inherit its capture history — silently
    /// misattributing bytes to the wrong endpoint.
    ///
    /// A residual risk remains in pass 2: after a reconnect, if a duplicate
    /// disappeared, ordinal pairing can still misattribute. Nothing in the
    /// GATT database distinguishes them at that point, so the alternative is
    /// discarding history on every reconnect, which this tool exists to keep.
    private static func pair<Wrapper: AnyObject, Live: AnyObject>(
        live: [Live],
        existing: [Wrapper],
        liveUUID: (Live) -> CBUUID,
        wrapperUUID: (Wrapper) -> CBUUID,
        boundObject: (Wrapper) -> Live?
    ) -> [(live: Live, reused: Wrapper?)] {
        var unclaimed = existing
        var result: [(live: Live, reused: Wrapper?)] = []
        result.reserveCapacity(live.count)

        // Pass 1 — object identity.
        var identityMatch: [ObjectIdentifier: Wrapper] = [:]
        for wrapper in unclaimed {
            if let object = boundObject(wrapper) {
                identityMatch[ObjectIdentifier(object)] = wrapper
            }
        }
        var claimed = Set<ObjectIdentifier>()
        for object in live {
            if let wrapper = identityMatch[ObjectIdentifier(object)] {
                claimed.insert(ObjectIdentifier(wrapper))
                result.append((object, wrapper))
            } else {
                result.append((object, nil))
            }
        }
        unclaimed.removeAll { claimed.contains(ObjectIdentifier($0)) }

        // Pass 2 — UUID + ordinal among what identity did not claim.
        var pool: [String: Wrapper] = [:]
        var seen: [CBUUID: Int] = [:]
        for wrapper in unclaimed {
            let uuid = wrapperUUID(wrapper)
            let ordinal = seen[uuid, default: 0]
            seen[uuid] = ordinal + 1
            pool["\(uuid.uuidString)#\(ordinal)"] = wrapper
        }
        var assigned: [CBUUID: Int] = [:]
        for index in result.indices where result[index].reused == nil {
            let uuid = liveUUID(result[index].live)
            let ordinal = assigned[uuid, default: 0]
            assigned[uuid] = ordinal + 1
            if let wrapper = pool.removeValue(forKey: "\(uuid.uuidString)#\(ordinal)") {
                result[index].reused = wrapper
            }
        }
        return result
    }

    private func mergedServices(
        _ cbServices: [CBService],
        reusing existing: [DiscoveredService]
    ) -> [DiscoveredService] {
        Self.pair(
            live: cbServices,
            existing: existing,
            liveUUID: \.uuid,
            wrapperUUID: \.uuid,
            boundObject: { $0.isBound ? $0.service : nil }
        ).map { pairing in
            if let reused = pairing.reused {
                reused.adopt(pairing.live)
                return reused
            }
            return DiscoveredService(service: pairing.live)
        }
    }

    private func mergedCharacteristics(
        _ cbCharacteristics: [CBCharacteristic],
        reusing existing: [DiscoveredCharacteristic],
        peripheralID: UUID
    ) -> [DiscoveredCharacteristic] {
        Self.pair(
            live: cbCharacteristics,
            existing: existing,
            liveUUID: \.uuid,
            wrapperUUID: \.uuid,
            boundObject: { $0.isBound ? $0.characteristic : nil }
        ).map { pairing in
            if let reused = pairing.reused {
                reused.adopt(pairing.live)
                return reused
            }
            return DiscoveredCharacteristic(
                characteristic: pairing.live,
                peripheralID: peripheralID
            )
        }
    }

    /// Clears connection state when the radio goes away underneath us —
    /// CoreBluetooth sends no disconnect callbacks in that case.
    private func handleRadioLoss() {
        // Cancelled unconditionally: the caller has usually already overwritten
        // `scanState`, so testing it here would never fire.
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil

        for peripheral in peripherals where peripheral.connectionState != .disconnected {
            peripheral.connectionState = .disconnected
            peripheral.services.forEach { $0.invalidateBinding() }
        }
        connectedPeripheral = nil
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
                handleRadioLoss()
                scanState = .unavailable("Bluetooth is turned off.")
                appendLog("Bluetooth turned off.", level: .warning)
            case .unauthorized:
                handleRadioLoss()
                scanState = .unavailable("This app is not authorised to use Bluetooth.")
                appendLog("Bluetooth permission denied.", level: .error)
            case .unsupported:
                scanState = .unavailable("Bluetooth LE is not supported on this device.")
                appendLog("Bluetooth LE unsupported.", level: .error)
            case .resetting:
                handleRadioLoss()
                scanState = .unavailable("Bluetooth is restarting…")
                appendLog("Bluetooth is resetting.", level: .warning)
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
        // Snapshot synchronously: the dictionary is only valid for the
        // duration of this callback.
        let snapshot = AdvertisementSnapshot(advertisementData)
        let rssiValue = RSSI.intValue
        let gapName = peripheral.name

        MainActor.assumeIsolated {
            if let existing = peripheralsByID[peripheral.identifier] {
                // With duplicate discoveries enabled this fires on every
                // advertisement — tens of times a second per device — so only
                // publish when something actually changed. Otherwise every
                // row in the list is invalidated continuously.
                if existing.rssi != rssiValue {
                    existing.rssi = rssiValue
                }
                if existing.advertisement != snapshot {
                    existing.advertisement = snapshot
                }
                // A device may start advertising a name only later.
                if let better = gapName ?? snapshot.localName,
                   existing.name != better,
                   existing.hasPlaceholderName || gapName != nil {
                    existing.name = better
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
            // Always `nil`: the configured filter narrows *scanning*, not GATT
            // enumeration. A probe tool should show everything the peripheral
            // exposes once connected.
            peripheral.discoverServices(nil)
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

            // The wrappers are kept deliberately: they hold snapshotted
            // properties and the captured `valueHistory`, which is the whole
            // point of the tool. But CoreBluetooth has invalidated the objects
            // behind them, so the bindings are dropped until rediscovery
            // rebinds them — otherwise a retained wrapper would still look
            // usable.
            discovered.services.forEach { $0.invalidateBinding() }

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
}

// MARK: - CBPeripheralDelegate

extension BLEManager: CBPeripheralDelegate {

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverServices error: Error?
    ) {
        // Read `peripheral.services` synchronously — CoreBluetooth mutates it
        // as discovery proceeds.
        let services = peripheral.services ?? []
        let reason = error?.localizedDescription

        MainActor.assumeIsolated {
            guard let discovered = peripheralsByID[peripheral.identifier] else { return }

            if let reason {
                appendLog("Service discovery failed: \(reason)", level: .error)
                return
            }

            discovered.services = mergedServices(services, reusing: discovered.services)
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

            wrapper.characteristics = mergedCharacteristics(
                characteristics,
                reusing: wrapper.characteristics,
                peripheralID: discovered.id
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
            let owner = peripheralsByID[peripheral.identifier]
            if let reason {
                appendLog("Read failed on \(uuidString): \(reason)",
                          level: .error, source: owner?.name)
                return
            }
            guard let value else { return }

            owner?.characteristic(for: characteristic)?
                .record(value, direction: .inbound)

            appendLog(
                "RX \(uuidString) [\(HexFormatter.spaced(value))] (\(value.count)B)",
                level: .inbound,
                source: owner?.name
            )
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        let uuidString = characteristic.uuid.uuidString
        let reason = error?.localizedDescription

        MainActor.assumeIsolated {
            let owner = peripheralsByID[peripheral.identifier]
            if let reason {
                appendLog("Write failed on \(uuidString): \(reason)",
                          level: .error, source: owner?.name)
            } else {
                // Logged explicitly: `write()` reports the TX optimistically,
                // before the peripheral has acknowledged it. Without this an
                // ACKed write is indistinguishable from a dropped one.
                appendLog("TX acknowledged for \(uuidString).",
                          level: .outbound, source: owner?.name)
            }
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
            let owner = peripheralsByID[peripheral.identifier]
            if let reason {
                appendLog("Could not change notifications on \(uuidString): \(reason)",
                          level: .error, source: owner?.name)
                return
            }
            owner?.characteristic(for: characteristic)?.isNotifying = isNotifying
            appendLog("Notifications \(isNotifying ? "on" : "off") for \(uuidString).",
                      source: owner?.name)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didModifyServices invalidatedServices: [CBService]
    ) {
        let invalidated = Set(invalidatedServices.map(ObjectIdentifier.init))
        let count = invalidatedServices.count

        MainActor.assumeIsolated {
            guard let discovered = peripheralsByID[peripheral.identifier] else { return }
            appendLog(
                "\(count) service(s) invalidated; rediscovering.",
                level: .warning,
                source: discovered.name
            )
            // Unbind just the invalidated ones, so no operation is issued
            // against them in the window before rediscovery completes. The
            // wrappers stay in the list (with their history) and
            // `mergedServices` rebinds or drops them.
            for service in discovered.services
            where invalidated.contains(ObjectIdentifier(service.service)) {
                service.invalidateBinding()
            }
            peripheral.discoverServices(nil)
        }
    }

    /// CoreBluetooth signals that its write-without-response buffer has drained.
    nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard let discovered = peripheralsByID[peripheral.identifier] else { return }
            appendLog("Ready to send write-without-response again.", source: discovered.name)
        }
    }
}
