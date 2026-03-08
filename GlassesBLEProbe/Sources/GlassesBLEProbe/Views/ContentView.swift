import SwiftUI

struct ContentView: View {
    @StateObject private var ble = BLEManager()

    var body: some View {
        NavigationSplitView {
            PeripheralListView(ble: ble)
        } detail: {
            if let connected = ble.connectedPeripheral {
                PeripheralDetailView(peripheral: connected, ble: ble)
            } else {
                placeholderDetail
            }
        }
    }

    private var placeholderDetail: some View {
        VStack(spacing: 12) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("Select a peripheral to connect")
                .foregroundStyle(.secondary)
        }
    }
}
