import SwiftUI

struct PeripheralDetailView: View {
    @ObservedObject var peripheral: DiscoveredPeripheral
    @ObservedObject var ble: BLEManager

    @State private var tab: Tab = .services
    @State private var writeTarget: DiscoveredCharacteristic?

    enum Tab: String, CaseIterable, Identifiable {
        case services = "Services"
        case advert   = "Advertisement"
        case log      = "Log"

        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()

            Picker("View", selection: $tab) {
                ForEach(Tab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal)
            .padding(.vertical, 8)

            Divider()

            switch tab {
            case .services:
                ServicesView(peripheral: peripheral, ble: ble) { writeTarget = $0 }
            case .advert:
                AdvertisementView(peripheral: peripheral)
            case .log:
                LogView(ble: ble)
            }
        }
        .navigationTitle(peripheral.name)
        .sheet(item: $writeTarget) { characteristic in
            WriteCharacteristicSheet(characteristic: characteristic, ble: ble)
        }
        // Dismiss the write sheet if the peripheral goes away underneath it;
        // its characteristic can no longer be written to.
        .onChange(of: peripheral.connectionState) { _, newState in
            if newState == .disconnected { writeTarget = nil }
        }
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                Text(peripheral.id.uuidString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)

                HStack(spacing: 6) {
                    Text(stateLabel).foregroundStyle(stateColor)
                    Text("·").foregroundStyle(.secondary)
                    Text("\(peripheral.rssi) dBm").foregroundStyle(.secondary)
                }
                .font(.caption)
            }

            Spacer()

            Button(peripheral.connectionState == .disconnected ? "Connect" : "Disconnect") {
                ble.toggleConnection(for: peripheral)
            }
            .buttonStyle(.bordered)
            .disabled(peripheral.connectionState == .connecting)
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
    }

    private var stateLabel: String {
        switch peripheral.connectionState {
        case .connected:    return "Connected"
        case .connecting:   return "Connecting…"
        case .disconnected: return "Disconnected"
        }
    }

    private var stateColor: Color {
        switch peripheral.connectionState {
        case .connected:    return .green
        case .connecting:   return .orange
        case .disconnected: return .red
        }
    }
}

// MARK: - ServicesView

struct ServicesView: View {
    @ObservedObject var peripheral: DiscoveredPeripheral
    @ObservedObject var ble: BLEManager
    let onWrite: (DiscoveredCharacteristic) -> Void

    var body: some View {
        if peripheral.services.isEmpty {
            ContentUnavailableView {
                Label("No services", systemImage: "list.bullet.indent")
            } description: {
                Text(peripheral.connectionState.isConnected
                     ? "Discovering services…"
                     : "Connect to the peripheral to discover its GATT services.")
            }
        } else {
            List {
                ForEach(peripheral.services) { service in
                    ServiceSection(service: service, ble: ble, onWrite: onWrite)
                }
            }
        }
    }
}

// MARK: - ServiceSection

struct ServiceSection: View {
    @ObservedObject var service: DiscoveredService
    @ObservedObject var ble: BLEManager
    let onWrite: (DiscoveredCharacteristic) -> Void

    var body: some View {
        Section {
            if service.characteristics.isEmpty {
                Text("No characteristics")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(service.characteristics) { characteristic in
                    CharacteristicRow(
                        characteristic: characteristic,
                        ble: ble,
                        onWrite: onWrite
                    )
                }
            }
        } header: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(service.displayName).fontWeight(.semibold)
                    if !GATTRegistry.isStandard(service.uuid) {
                        CustomUUIDBadge()
                    }
                }
                Text(service.uuid.uuidString)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        }
    }
}

// MARK: - CharacteristicRow

struct CharacteristicRow: View {
    @ObservedObject var characteristic: DiscoveredCharacteristic
    @ObservedObject var ble: BLEManager
    let onWrite: (DiscoveredCharacteristic) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(characteristic.displayName).fontWeight(.medium)
                        if !GATTRegistry.isStandard(characteristic.uuid) {
                            CustomUUIDBadge()
                        }
                    }
                    Text(characteristic.uuid.uuidString)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Spacer(minLength: 8)
                actions
            }

            Text(characteristic.propertiesDescription)
                .font(.caption2)
                .foregroundStyle(.secondary)

            if let latest = characteristic.lastValue {
                ValueDisplay(
                    snapshot: latest,
                    historyCount: characteristic.valueHistory.count
                )
            }
        }
        .padding(.vertical, 4)
    }

    /// Disabled while the wrapper's CoreBluetooth object is stale — after a
    /// disconnect or service invalidation, until rediscovery rebinds it. The
    /// row stays visible because its capture history is still worth reading.
    private var actions: some View {
        HStack(spacing: 6) {
            if characteristic.isReadable {
                Button("Read") { ble.read(characteristic) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            if characteristic.isSubscribable {
                Button(characteristic.isNotifying ? "Unsubscribe" : "Subscribe") {
                    ble.setNotify(!characteristic.isNotifying, for: characteristic)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            if characteristic.isWritable {
                Button("Write") { onWrite(characteristic) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
            }
        }
        .disabled(!characteristic.isBound)
    }
}

// MARK: - CustomUUIDBadge

/// Marks a vendor-defined UUID. These are the interesting ones when mapping an
/// undocumented protocol — the standard ones already have published meanings.
struct CustomUUIDBadge: View {
    var body: some View {
        Text("CUSTOM")
            .font(.system(size: 9, weight: .semibold))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(.tint.opacity(0.15), in: Capsule())
            .foregroundStyle(.tint)
    }
}

// MARK: - ValueDisplay

struct ValueDisplay: View {
    let snapshot: BLEValueSnapshot
    let historyCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Image(systemName: snapshot.direction.symbolName)
                    .font(.caption2)
                    .foregroundStyle(snapshot.direction == .inbound ? .green : .blue)
                Text(snapshot.hexString)
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
            }

            Text(snapshot.asciiString)
                .font(.system(.caption2, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)

            HStack(spacing: 6) {
                Text("\(snapshot.byteCount) B")
                Text("·")
                Text(snapshot.timestamp, format: .dateTime.hour().minute().second())
                if historyCount > 1 {
                    Text("·")
                    Text("\(historyCount) samples")
                }
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - AdvertisementView

/// The advertisement packet, which is often where a proprietary protocol
/// exposes state without any connection at all.
struct AdvertisementView: View {
    @ObservedObject var peripheral: DiscoveredPeripheral

    var body: some View {
        let rows = peripheral.advertisement.displayRows

        if rows.isEmpty {
            ContentUnavailableView {
                Label("No advertisement data", systemImage: "dot.radiowaves.left.and.right")
            } description: {
                Text("This peripheral advertises no additional payload.")
            }
        } else {
            List {
                ForEach(rows, id: \.label) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.label)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(row.value)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
    }
}
