import SwiftUI

struct ContentView: View {
    @StateObject private var ble = BLEManager()

    /// Drives the detail column.
    ///
    /// A `NavigationSplitView` whose detail is chosen by some unrelated
    /// `@Published` value never pushes in the compact (iPhone) presentation —
    /// there, the sidebar becomes a `NavigationStack` root and only a
    /// selection change or a `NavigationLink` pushes the detail. Selection has
    /// to be explicit for the iOS build to work at all.
    @State private var selectedPeripheralID: UUID?

    private var selectedPeripheral: DiscoveredPeripheral? {
        guard let selectedPeripheralID else { return nil }
        return ble.peripherals.first { $0.id == selectedPeripheralID }
    }

    var body: some View {
        NavigationSplitView {
            PeripheralListView(ble: ble, selection: $selectedPeripheralID)
                #if os(macOS)
                .navigationSplitViewColumnWidth(min: 260, ideal: 300)
                #endif
        } detail: {
            if let selectedPeripheral {
                PeripheralDetailView(peripheral: selectedPeripheral, ble: ble)
            } else {
                PlaceholderDetailView(ble: ble)
            }
        }
    }
}

// MARK: - PlaceholderDetailView

/// Shown before a peripheral is selected. Still exposes the log, because the
/// scan itself is often what you want to read first.
private struct PlaceholderDetailView: View {
    @ObservedObject var ble: BLEManager

    var body: some View {
        VStack(spacing: 0) {
            ContentUnavailableView {
                Label("No peripheral selected", systemImage: "antenna.radiowaves.left.and.right")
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
