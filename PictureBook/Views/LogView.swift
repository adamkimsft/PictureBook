import SwiftUI

/// Shows the in-app diagnostic log. Opened by tapping the version label on the bookshelf.
struct LogView: View {
    @Environment(\.dismiss) private var dismiss
    private let log = AppLog.shared

    var body: some View {
        NavigationStack {
            List(log.entries.reversed()) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.date.formatted(date: .omitted, time: .standard))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Text(entry.message)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                }
            }
            .overlay {
                if log.entries.isEmpty {
                    ContentUnavailableView("No Log Entries", systemImage: "doc.text", description: Text("The log is cleared each time the app launches."))
                }
            }
            .navigationTitle("Log")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("Clear", role: .destructive) { log.clear() }
                        .disabled(log.entries.isEmpty)
                    Spacer()
                    ShareLink(item: log.text)
                        .disabled(log.entries.isEmpty)
                }
            }
            .onAppear { log.pruneExpired() }
        }
    }
}
