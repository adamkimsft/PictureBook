import Foundation
import Observation
import os

/// A lightweight in-app diagnostic log, viewable from the bookshelf.
/// Entries live only in memory, so the log starts empty on every launch;
/// entries older than a day are also dropped if the app stays running that long.
@MainActor
@Observable
final class AppLog {
    static let shared = AppLog()

    struct Entry: Identifiable {
        let id = UUID()
        let date: Date
        let message: String
    }

    /// How long an entry is kept while the app keeps running.
    static let maxAge: TimeInterval = 24 * 60 * 60

    private(set) var entries: [Entry] = []

    @ObservationIgnored private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "PictureBook", category: "AppLog")

    private init() {}

    func add(_ message: String) {
        logger.log("\(message, privacy: .public)")
        pruneExpired()
        entries.append(Entry(date: .now, message: message))
    }

    /// Logs from any thread or actor.
    nonisolated static func log(_ message: String) {
        Task { @MainActor in shared.add(message) }
    }

    func pruneExpired() {
        let cutoff = Date.now.addingTimeInterval(-Self.maxAge)
        if entries.contains(where: { $0.date < cutoff }) {
            entries.removeAll { $0.date < cutoff }
        }
    }

    func clear() {
        entries.removeAll()
    }

    /// The whole log as plain text, for sharing.
    var text: String {
        entries.map { "\($0.date.formatted(date: .omitted, time: .standard))  \($0.message)" }
            .joined(separator: "\n")
    }
}
