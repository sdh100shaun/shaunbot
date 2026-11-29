import SwiftUI

#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct LogView: View {
    @ObservedObject var ble: BLEManager

    @State private var filter: Filter = .all
    @State private var exportMessage: String?

    /// The most recently saved capture, offered for sharing.
    ///
    /// On iOS the Documents container is not browsable, so without a share
    /// route a saved capture cannot be retrieved at all.
    @State private var savedFile: URL?

    enum Filter: String, CaseIterable, Identifiable {
        case all     = "All"
        case traffic = "Traffic"
        case issues  = "Issues"

        var id: String { rawValue }

        func matches(_ entry: BLELogEntry) -> Bool {
            switch self {
            case .all:
                return true
            case .traffic:
                return entry.level == .inbound || entry.level == .outbound
            case .issues:
                return entry.level == .warning || entry.level == .error
            }
        }
    }

    /// Newest first. `reversed()` yields a `ReversedCollection`, so wrap it in
    /// `Array` to match the declared type.
    private var entries: [BLELogEntry] {
        Array(ble.log.filter(filter.matches).reversed())
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()

            if entries.isEmpty {
                ContentUnavailableView {
                    Label("Nothing logged", systemImage: "doc.plaintext")
                } description: {
                    // Both arms are reachable: the log starts with the config
                    // preamble, but `Clear` genuinely empties it.
                    Text(ble.log.isEmpty
                         ? "Scan and connect to record BLE events."
                         : "No entries match this filter.")
                }
            } else {
                List(entries) { entry in
                    LogEntryRow(entry: entry)
                        .listRowSeparator(.hidden)
                        .listRowInsets(
                            EdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10)
                        )
                }
                .listStyle(.plain)
            }
        }
    }

    // MARK: - Controls

    private var controls: some View {
        VStack(spacing: 6) {
            HStack {
                Picker("Filter", selection: $filter) {
                    ForEach(Filter.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Spacer(minLength: 8)

                Button("Copy") { copyLog() }
                    .controlSize(.small)
                    .disabled(ble.log.isEmpty)

                Button("Save") { saveLog() }
                    .controlSize(.small)
                    .disabled(ble.log.isEmpty)

                if let savedFile {
                    ShareLink(item: savedFile) {
                        Text("Share")
                    }
                    .controlSize(.small)
                }

                // Wrapped rather than passed as `action: ble.clearLog`:
                // referencing a method on a @MainActor type as a plain
                // `() -> Void` trips strict-concurrency checking.
                Button("Clear") { ble.clearLog() }
                    .controlSize(.small)
                    .disabled(ble.log.isEmpty)
            }

            if let exportMessage {
                Text(exportMessage)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    // MARK: - Export

    /// Exports exactly what the filter is showing, oldest first — the
    /// workflow is "filter to Traffic, then save and diff", so exporting the
    /// unfiltered log would defeat the filter.
    private var exportEntries: [BLELogEntry] {
        ble.log.filter(filter.matches)
    }

    private func copyLog() {
        let selected = exportEntries
        let text = ble.exportedLog(selected)
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
        show("Copied \(selected.count) line(s) to the clipboard.")
    }

    private func saveLog() {
        do {
            let url = try ble.writeLogToDocuments(exportEntries)
            savedFile = url
            #if os(macOS)
            // The full path, not "Documents/…": under the App Sandbox this is
            // ~/Library/Containers/<bundle-id>/Data/Documents, not ~/Documents.
            show("Saved \(exportEntries.count) line(s) to \(url.path)")
            #else
            // A path is useless on iOS, where the container is not browsable.
            show("Saved \(exportEntries.count) line(s) as \(url.lastPathComponent) — use Share to export.")
            #endif
        } catch {
            show("Save failed: \(error.localizedDescription)")
        }
    }

    private func show(_ message: String) {
        exportMessage = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            if exportMessage == message { exportMessage = nil }
        }
    }
}

// MARK: - LogEntryRow

struct LogEntryRow: View {
    let entry: BLELogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbolName)
                .font(.caption2)
                .foregroundStyle(tint)
                .frame(width: 14)

            Text(entry.message)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(textTint)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(entry.timestamp, format: .dateTime.hour().minute().second())
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    private var symbolName: String {
        switch entry.level {
        case .info:     return "info.circle"
        case .warning:  return "exclamationmark.triangle"
        case .error:    return "xmark.octagon"
        case .inbound:  return "arrow.down"
        case .outbound: return "arrow.up"
        }
    }

    private var tint: Color {
        switch entry.level {
        case .info:     return .secondary
        case .warning:  return .orange
        case .error:    return .red
        case .inbound:  return .green
        case .outbound: return .blue
        }
    }

    private var textTint: Color {
        switch entry.level {
        case .error:   return .red
        case .warning: return .orange
        default:       return .primary
        }
    }
}
