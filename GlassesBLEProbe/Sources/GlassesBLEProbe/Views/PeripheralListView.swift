import SwiftUI

struct PeripheralListView: View {
    @ObservedObject var ble: BLEManager

    /// Bound to the split view's detail column. The row itself must not be a
    /// `Button`, or it would swallow the selection tap — connect/disconnect is
    /// a separate control.
    @Binding var selection: UUID?

    var body: some View {
        List(ble.peripherals, selection: $selection) { peripheral in
            // NavigationLink, not just the selection binding. The binding
            // drives the detail column at regular width, but in the collapsed
            // iPhone presentation the sidebar becomes a NavigationStack and
            // needs an actual link to push — changing the detail's contents
            // alone leaves the user sitting on the list. A value-based link
            // whose value matches the selection type gives both behaviours.
            NavigationLink(value: peripheral.id) {
                PeripheralRow(peripheral: peripheral, ble: ble)
            }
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
                .disabled(!ble.scanState.canStartScan)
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

                HStack(spacing: 6) {
                    RSSIBadge(rssi: peripheral.rssi)
                    if let company = peripheral.advertisement.companyIdentifier {
                        Text(companyLabel(company))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer(minLength: 4)

            connectControl
        }
        .padding(.vertical, 2)
    }

    private func companyLabel(_ identifier: UInt16) -> String {
        CompanyRegistry.name(for: identifier) ?? String(format: "0x%04X", identifier)
    }

    @ViewBuilder
    private var connectControl: some View {
        switch peripheral.connectionState {
        case .connecting:
            ProgressView().controlSize(.small)
        case .connected:
            Button("Disconnect") { ble.disconnect(from: peripheral) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .tint(.green)
        case .disconnected:
            Button("Connect") { ble.connect(to: peripheral) }
                .buttonStyle(.bordered)
                .controlSize(.small)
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
