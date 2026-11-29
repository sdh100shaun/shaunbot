import SwiftUI

/// Sends an arbitrary hex payload to a writable characteristic.
///
/// Payloads are always typed in by hand — this app ships no device-specific
/// command bytes.
struct WriteCharacteristicSheet: View {
    @ObservedObject var characteristic: DiscoveredCharacteristic
    @ObservedObject var ble: BLEManager

    @Environment(\.dismiss) private var dismiss

    @State private var hexInput = ""
    @State private var parseError: String?

    /// Defaulted in `onAppear` from what the characteristic actually supports.
    /// Starting at `true` unconditionally made every send to a
    /// write-without-response-only characteristic log a spurious warning.
    @State private var withResponse = false

    /// Parsed bytes, or `nil` while the field is empty or malformed.
    private var parsedBytes: [UInt8]? {
        guard case .success(let bytes) = HexFormatter.parse(hexInput) else { return nil }
        return bytes
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Target") {
                    LabeledContent("Characteristic", value: characteristic.displayName)
                    LabeledContent("UUID", value: characteristic.uuid.uuidString)
                    LabeledContent("Properties", value: characteristic.propertiesDescription)
                }

                Section {
                    TextField("AA 01 02 FF", text: $hexInput)
                        .font(.system(.body, design: .monospaced))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                        .onSubmit { send() }

                    if characteristic.supportsWriteWithResponse {
                        Toggle("Request a response", isOn: $withResponse)
                    }
                } header: {
                    Text("Payload")
                } footer: {
                    footer
                }

                if !characteristic.valueHistory.isEmpty {
                    Section("Recent values") {
                        ForEach(characteristic.valueHistory.suffix(5).reversed()) { snapshot in
                            Button {
                                hexInput = snapshot.hexString
                                parseError = nil
                            } label: {
                                HStack {
                                    Image(systemName: snapshot.direction.symbolName)
                                        .font(.caption2)
                                        .foregroundStyle(
                                            snapshot.direction == .inbound ? .green : .blue
                                        )
                                    Text(snapshot.hexString)
                                        .font(.system(.caption, design: .monospaced))
                                    Spacer()
                                    Text("\(snapshot.byteCount) B")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .onAppear { withResponse = characteristic.supportsWriteWithResponse }
            .navigationTitle("Write Payload")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Send") { send() }
                        .disabled(parsedBytes == nil || !characteristic.isBound)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 420)
        #endif
    }

    // MARK: - Footer

    @ViewBuilder
    private var footer: some View {
        if !characteristic.isBound {
            Text("This characteristic is awaiting rediscovery and cannot be written to.")
                .foregroundStyle(.orange)
        } else if let parseError {
            Text(parseError).foregroundStyle(.red)
        } else if let parsedBytes {
            Text("\(parsedBytes.count) byte(s): \(HexFormatter.spaced(Data(parsedBytes)))")
                .font(.system(.caption2, design: .monospaced))
        } else {
            Text("Space-, comma- or colon-separated hex bytes. An unseparated run such as AA01FF also works.")
        }
    }

    // MARK: - Actions

    private func send() {
        switch HexFormatter.parse(hexInput) {
        case .success(let bytes):
            parseError = nil
            ble.write(bytes: bytes, to: characteristic, withResponse: withResponse)
            dismiss()
        case .failure(let error):
            parseError = error.localizedDescription
        }
    }
}
