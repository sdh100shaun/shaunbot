import SwiftUI

struct PeripheralDetailView: View {
    @ObservedObject var peripheral: DiscoveredPeripheral
    @ObservedObject var ble: BLEManager

    @State private var selectedTab: DetailTab = .services
    @State private var showWriteSheet = false
    @State private var writeTarget: DiscoveredCharacteristic?

    enum DetailTab: String, CaseIterable {
        case services = "Services"
        case log      = "Log"
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            Picker("Tab", selection: $selectedTab) {
                ForEach(DetailTab.allCases, id: \.self) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.vertical, 8)

            switch selectedTab {
            case .services:
                ServicesView(peripheral: peripheral) { characteristic in
                    writeTarget = characteristic
                    showWriteSheet = true
                }
            case .log:
                LogView(log: ble.log) { ble.clearLog() }
            }
        }
        .navigationTitle(peripheral.name)
        .sheet(item: $writeTarget) { char in
            WriteCharacteristicSheet(characteristic: char, ble: ble)
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(peripheral.id.uuidString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(peripheral.isConnected ? "Connected" : "Disconnected")
                    .font(.caption)
                    .foregroundStyle(peripheral.isConnected ? .green : .red)
            }
            Spacer()
            Button {
                if peripheral.isConnected {
                    ble.disconnect(from: peripheral)
                } else {
                    ble.connect(to: peripheral)
                }
            } label: {
                Text(peripheral.isConnected ? "Disconnect" : "Connect")
            }
            .buttonStyle(.bordered)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }
}

// MARK: - ServicesView

struct ServicesView: View {
    @ObservedObject var peripheral: DiscoveredPeripheral
    let onWriteTap: (DiscoveredCharacteristic) -> Void

    var body: some View {
        if peripheral.services.isEmpty {
            ContentUnavailableView(
                "No services discovered",
                systemImage: "square.stack.3d.up.slash",
                description: Text("Connect to the peripheral first.")
            )
        } else {
            List {
                ForEach(peripheral.services) { service in
                    ServiceSection(service: service, onWriteTap: onWriteTap)
                }
            }
        }
    }
}

// MARK: - ServiceSection

struct ServiceSection: View {
    @ObservedObject var service: DiscoveredService
    let onWriteTap: (DiscoveredCharacteristic) -> Void

    var body: some View {
        Section(header: serviceHeader) {
            ForEach(service.characteristics) { characteristic in
                CharacteristicRow(characteristic: characteristic, onWriteTap: onWriteTap)
            }
        }
    }

    private var serviceHeader: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(service.displayName).fontWeight(.semibold)
            Text(service.id.uuidString).font(.caption2).foregroundStyle(.secondary)
        }
    }
}

// MARK: - CharacteristicRow

struct CharacteristicRow: View {
    @ObservedObject var characteristic: DiscoveredCharacteristic
    let onWriteTap: (DiscoveredCharacteristic) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(characteristic.displayName).fontWeight(.medium)
                    Text(characteristic.id.uuidString)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if characteristic.characteristic.properties.contains(.write)
                    || characteristic.characteristic.properties.contains(.writeWithoutResponse) {
                    Button("Write") { onWriteTap(characteristic) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }

            Text(characteristic.propertiesDescription)
                .font(.caption)
                .foregroundStyle(.secondary)

            if let snapshot = characteristic.valueHistory.last {
                ValueDisplay(snapshot: snapshot)
            }
        }
        .padding(.vertical, 4)
    }
}

// MARK: - ValueDisplay

struct ValueDisplay: View {
    let snapshot: BLEValueSnapshot

    @State private var showHistory = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("HEX")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, alignment: .leading)
                Text(snapshot.hexString)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(2)
            }
            HStack(spacing: 8) {
                Text("ASCII")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(width: 28, alignment: .leading)
                Text(snapshot.asciiString)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(snapshot.timestamp, style: .time)
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(8)
        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - WriteCharacteristicSheet

struct WriteCharacteristicSheet: View {
    let characteristic: DiscoveredCharacteristic
    @ObservedObject var ble: BLEManager

    @Environment(\.dismiss) private var dismiss
    @State private var hexInput: String = ""
    @State private var withResponse: Bool = true
    @State private var parseError: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Characteristic") {
                    LabeledContent("Name", value: characteristic.displayName)
                    LabeledContent("UUID", value: characteristic.id.uuidString)
                }

                Section {
                    TextField("e.g. AA 01 02 FF", text: $hexInput)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                    #if os(iOS)
                        .textInputAutocapitalization(.characters)
                    #endif
                    Toggle("Request response", isOn: $withResponse)
                } header: {
                    Text("Payload (hex bytes, space-separated)")
                } footer: {
                    if let error = parseError {
                        Text(error).foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Write Characteristic")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { sendPayload() }
                        .disabled(hexInput.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    private func sendPayload() {
        let tokens = hexInput.split(separator: " ").map { String($0) }
        var bytes: [UInt8] = []
        for token in tokens {
            guard let byte = UInt8(token, radix: 16) else {
                parseError = "Invalid hex token: '\(token)'"
                return
            }
            bytes.append(byte)
        }
        parseError = nil
        ble.write(bytes: bytes, to: characteristic, withResponse: withResponse)
        dismiss()
    }
}
