import SwiftUI

struct PeripheralListView: View {
    @ObservedObject var ble: BLEManager

    var body: some View {
        List(ble.peripherals) { peripheral in
            PeripheralRow(peripheral: peripheral, ble: ble)
        }
        .navigationTitle("Peripherals")
        .toolbar { scanButton }
        .overlay { emptyState }
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var scanButton: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            if ble.scanState.isScanning {
                Button {
                    ble.stopScan()
                } label: {
                    Label("Stop", systemImage: "stop.fill")
                }
                .tint(.red)
            } else {
                Button {
                    ble.startScan()
                } label: {
                    Label("Scan", systemImage: "arrow.clockwise")
                }
                .disabled(!ble.scanState.canScan)
            }
        }
    }

    // MARK: - Empty state

    @ViewBuilder
    private var emptyState: some View {
        if ble.peripherals.isEmpty {
            switch ble.scanState {
            case .unavailable(let reason):
                ContentUnavailableView {
                    Label("Bluetooth unavailable", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(reason)
                }

            case .initialising:
                ProgressView("Starting Bluetooth…")

            case .scanning:
                VStack(spacing: 10) {
                    ProgressView()
                    Text("Scanning…").foregroundStyle(.secondary)
                }

            case .idle:
                ContentUnavailableView {
                    Label(
                        "No peripherals",
                        systemImage: "antenna.radiowaves.left.and.right.slash"
                    )
                } description: {
                    Text("Tap Scan to search for nearby BLE devices.")
                }
            }
        }
    }
}

// MARK: - PeripheralRow

struct PeripheralRow: View {
    @ObservedObject var peripheral: DiscoveredPeripheral
    @ObservedObject var ble: BLEManager

    var body: some View {
        Button {
            ble.toggleConnection(for: peripheral)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(peripheral.name)
                        .fontWeight(.medium)
                        .lineLimit(1)

                    Text(peripheral.id.uuidString)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let company = peripheral.advertisement.companyIdentifier {
                        Text(companyLabel(company))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Spacer(minLength: 4)

                VStack(alignment: .trailing, spacing: 4) {
                    RSSIBadge(rssi: peripheral.rssi)
                    connectionBadge
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func companyLabel(_ identifier: UInt16) -> String {
        let hex = String(format: "0x%04X", identifier)
        return CompanyRegistry.name(for: identifier) ?? hex
    }

    @ViewBuilder
    private var connectionBadge: some View {
        switch peripheral.connectionState {
        case .connected:
            Text("Connected")
                .font(.caption2)
                .foregroundStyle(.green)
        case .connecting:
            Text("Connecting…")
                .font(.caption2)
                .foregroundStyle(.orange)
        case .disconnected:
            EmptyView()
        }
    }
}

// MARK: - RSSIBadge

struct RSSIBadge: View {
    let rssi: Int

    var body: some View {
        Text("\(rssi) dBm")
            .font(.caption2.monospacedDigit())
            .foregroundStyle(tint)
    }

    /// RSSI is negative; closer to zero is stronger.
    private var tint: Color {
        switch rssi {
        case -60...:      return .green
        case -80 ..< -60: return .orange
        default:          return .red
        }
    }
}
