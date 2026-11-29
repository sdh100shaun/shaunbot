import SwiftUI

struct ContentView: View {
    @StateObject private var ble = BLEManager()

    var body: some View {
        NavigationSplitView {
            PeripheralListView(ble: ble)
                #if os(macOS)
                .navigationSplitViewColumnWidth(min: 260, ideal: 300)
                #endif
        } detail: {
            if let connected = ble.connectedPeripheral {
                PeripheralDetailView(peripheral: connected, ble: ble)
            } else {
                PlaceholderDetailView(ble: ble)
            }
        }
    }
}

// MARK: - PlaceholderDetailView

/// Shown before a peripheral is connected. Still exposes the log, because the
/// scan itself is often what you want to read first.
private struct PlaceholderDetailView: View {
    @ObservedObject var ble: BLEManager

    var body: some View {
        VStack(spacing: 0) {
            ContentUnavailableView {
                Label("No peripheral connected", systemImage: "antenna.radiowaves.left.and.right")
            } description: {
                Text("Scan, then select a peripheral to inspect its GATT services.")
            }
            .frame(maxHeight: .infinity)

            Divider()

            LogView(ble: ble)
                .frame(maxHeight: 260)
        }
        .navigationTitle("GlassesBLEProbe")
    }
}
