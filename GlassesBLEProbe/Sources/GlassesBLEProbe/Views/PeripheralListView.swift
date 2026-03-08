import SwiftUI

struct PeripheralListView: View {
    @ObservedObject var ble: BLEManager

    var body: some View {
        List(ble.peripherals) { peripheral in
            PeripheralRow(peripheral: peripheral, ble: ble)
        }
        .navigationTitle("Peripherals")
        .toolbar { toolbarContent }
        .overlay {
            if ble.peripherals.isEmpty {
                emptyState
            }
        }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            switch ble.scanState {
            case .scanning:
                Button("Stop", systemImage: "stop.circle") {
                    ble.stopScan()
                }
                .tint(.red)
            default:
                Button("Scan", systemImage: "antenna.radiowaves.left.and.right") {
                    ble.startScan()
                }
                .disabled({
                    if case .bluetoothUnavailable = ble.scanState { return true }
                    return false
                }())
            }
        }
    }

    // MARK: - Empty state

    @ViewBuilder
    private var emptyState: some View {
        switch ble.scanState {
        case .bluetoothUnavailable(let reason):
            ContentUnavailableView(reason,
                                   systemImage: "bluetooth.slash",
                                   description: Text("Enable Bluetooth in System Settings."))
        case .scanning:
            VStack(spacing: 8) {
                ProgressView()
                Text("Scanning…").foregroundStyle(.secondary)
            }
        default:
            ContentUnavailableView("No peripherals found",
                                   systemImage: "antenna.radiowaves.left.and.right.slash",
                                   description: Text("Tap Scan to search for BLE devices."))
        }
    }
}

// MARK: - PeripheralRow

struct PeripheralRow: View {
    @ObservedObject var peripheral: DiscoveredPeripheral
    @ObservedObject var ble: BLEManager

    var body: some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(peripheral.name).fontWeight(.medium)
                Text(peripheral.id.uuidString)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 4) {
                RSSIBadge(rssi: peripheral.rssi)
                if peripheral.isConnected {
                    Text("Connected")
                        .font(.caption2)
                        .foregroundStyle(.green)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if peripheral.isConnected {
                ble.disconnect(from: peripheral)
            } else {
                ble.connect(to: peripheral)
            }
        }
    }
}

// MARK: - RSSIBadge

struct RSSIBadge: View {
    let rssi: Int

    var body: some View {
        Label("\(rssi) dBm", systemImage: signalIcon)
            .font(.caption2)
            .foregroundStyle(signalColor)
    }

    private var signalIcon: String {
        switch rssi {
        case -50...: return "wifi"
        case -70 ..< -50: return "wifi"
        default: return "wifi.slash"
        }
    }

    private var signalColor: Color {
        switch rssi {
        case -50...: return .green
        case -70 ..< -50: return .orange
        default: return .red
        }
    }
}
