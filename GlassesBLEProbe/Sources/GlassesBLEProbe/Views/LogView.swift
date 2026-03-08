import SwiftUI

struct LogView: View {
    let log: [BLELogEntry]
    let onClear: () -> Void

    var body: some View {
        List(log.reversed()) { entry in
            LogEntryRow(entry: entry)
                .listRowSeparator(.hidden)
        }
        .listStyle(.plain)
        .overlay {
            if log.isEmpty {
                ContentUnavailableView(
                    "No log entries",
                    systemImage: "text.page.slash",
                    description: Text("Connect to a peripheral to see BLE events.")
                )
            }
        }
        .toolbar {
            ToolbarItem(placement: .destructiveAction) {
                Button("Clear", role: .destructive, action: onClear)
                    .disabled(log.isEmpty)
            }
        }
    }
}

// MARK: - LogEntryRow

struct LogEntryRow: View {
    let entry: BLELogEntry

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: iconName)
                .foregroundStyle(iconColor)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.message)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(textColor)
                    .textSelection(.enabled)
                Text(entry.timestamp, style: .time)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    private var iconName: String {
        switch entry.level {
        case .info:    return "info.circle"
        case .warning: return "exclamationmark.triangle"
        case .error:   return "xmark.octagon"
        case .data:    return "arrow.left.arrow.right"
        }
    }

    private var iconColor: Color {
        switch entry.level {
        case .info:    return .blue
        case .warning: return .orange
        case .error:   return .red
        case .data:    return .green
        }
    }

    private var textColor: Color {
        switch entry.level {
        case .error:   return .red
        case .warning: return .orange
        default:       return .primary
        }
    }
}
