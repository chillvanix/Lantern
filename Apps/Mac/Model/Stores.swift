//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import Observation

@MainActor @Observable
final class DefaultsStore {
    private(set) var suite: String?
    private(set) var entries: [DefaultsEntry] = []
    private(set) var availableSuites: [String] = []
    private(set) var hasLoaded = false
    private(set) var lastUpdated: Date?
    /// Keys whose value changed in the last couple of seconds, for a highlight.
    private(set) var recentlyChanged: Set<String> = []

    func select(suite: String?) {
        guard suite != self.suite else { return }
        self.suite = suite
        entries = []
        hasLoaded = false
    }

    func apply(_ message: DefaultsChannel.DeviceMessage) {
        switch message {
        case .snapshot(let snapshot):
            availableSuites = snapshot.availableSuites
            guard snapshot.suite == suite else { return }
            let changed = hasLoaded ? changedKeys(from: entries, to: snapshot.entries) : []
            entries = snapshot.entries
            hasLoaded = true
            lastUpdated = .now
            flash(changed)
        }
    }

    private func changedKeys(from old: [DefaultsEntry], to new: [DefaultsEntry]) -> Set<String> {
        // Device data is untrusted: duplicates must not crash the app (`uniqueKeysWithValues` would trap).
        let previous = Dictionary(old.map { ($0.key, $0.value) }, uniquingKeysWith: { _, last in last })
        return Set(new.filter { previous[$0.key] != $0.value }.map(\.key))
    }

    private func flash(_ keys: Set<String>) {
        guard !keys.isEmpty else { return }
        recentlyChanged.formUnion(keys)
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            recentlyChanged.subtract(keys)
        }
    }
}

@MainActor @Observable
final class NetworkStore {
    private(set) var transactions: [HTTPTransaction] = []
    @ObservationIgnored private var index: [UUID: Int] = [:]

    var failedCount: Int { transactions.count { $0.isFailure } }
    var pendingCount: Int { transactions.count { $0.state == .pending } }
    var totalBytes: Int { transactions.reduce(0) { $0 + $1.responseSize } }

    func apply(_ message: NetworkChannel.DeviceMessage) {
        switch message {
        case .history(let all):
            // Merge rather than replace: after a reconnect the app's window may be shorter
            // than what this Mac already holds.
            apply(.update(all))
        case .update(let batch):
            for transaction in batch {
                if let position = index[transaction.id] {
                    transactions[position] = transaction
                } else {
                    index[transaction.id] = transactions.count
                    transactions.append(transaction)
                }
            }
        case .cleared:
            transactions = []
            index = [:]
        }
    }
}

@MainActor @Observable
final class LogStore {
    static let capacity = 20_000

    private(set) var entries: [LogEntry] = []
    private(set) var categories: [String] = []
    @ObservationIgnored private var ids: Set<UUID> = []

    var errorCount: Int { entries.count { $0.level >= .error } }

    func apply(_ message: LogsChannel.DeviceMessage) {
        switch message {
        case .history(let all):
            append(all) // merge; see NetworkStore
        case .append(let batch):
            append(batch)
        case .cleared:
            entries = []
            ids = []
            categories = []
        }
    }

    private func append(_ batch: [LogEntry]) {
        // A host can see an entry twice (history + live batch racing at connect time).
        let fresh = batch.filter { ids.insert($0.id).inserted }
        guard !fresh.isEmpty else { return }
        let lastDate = entries.last?.date
        entries.append(contentsOf: fresh)
        // A backlog (system log catch-up, a reconnect) can arrive older than what's shown.
        if let lastDate, fresh.contains(where: { $0.date < lastDate }) {
            entries.sort { $0.date < $1.date }
        }
        if entries.count > Self.capacity {
            let overflow = entries.prefix(entries.count - Self.capacity)
            overflow.forEach { ids.remove($0.id) }
            entries.removeFirst(overflow.count)
        }
        let newCategories = Set(fresh.map(\.category)).subtracting(categories)
        if !newCategories.isEmpty {
            categories = (categories + newCategories).sorted()
        }
    }
}

@MainActor @Observable
final class FileStore {
    private(set) var path = ""
    private(set) var listing: DirectoryListing?
    private(set) var isLoading = false
    private(set) var previewPath: String?
    private(set) var preview: FileContents?
    /// The current folder couldn't be listed.
    private(set) var error: String?
    /// The selected file couldn't be read.
    private(set) var previewError: String?
    /// A delete or download failed; shown as an alert, not over the listing.
    var actionError: String?
    private(set) var download: Download?

    struct Download: Equatable {
        let path: String
        let destination: URL
        var received: Int64 = 0
        var total: Int64 = 0
        var fraction: Double { total > 0 ? Double(received) / Double(total) : 0 }
    }

    func beginLoading(_ path: String) {
        self.path = path
        isLoading = true
        error = nil
    }

    func beginPreview(_ path: String) {
        previewPath = path
        preview = nil
        previewError = nil
    }

    func beginDownload(_ path: String, to destination: URL) -> Bool {
        guard download == nil, FileManager.default.createFile(atPath: destination.path, contents: nil) else { return false }
        download = Download(path: path, destination: destination)
        return true
    }

    /// Appends a chunk; returns the offset to ask for next, or `nil` when done (or failed).
    func receive(_ chunk: FileChunk) -> Int64? {
        guard var current = download, chunk.path == current.path, chunk.offset == current.received else { return nil }
        do {
            let handle = try FileHandle(forWritingTo: current.destination)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: chunk.data)
        } catch {
            actionError = "Couldn't write \(current.destination.lastPathComponent): \(error.localizedDescription)"
            download = nil
            return nil
        }
        current.received += Int64(chunk.data.count)
        current.total = chunk.totalSize
        guard !chunk.isLast, !chunk.data.isEmpty else {
            download = nil
            return nil
        }
        download = current
        return current.received
    }

    /// Whether the envelope answers what the window itself is waiting for: the folder it is
    /// loading, or the file it is previewing. Such an answer reaches the window even when a
    /// request (an agent's) asked the same question and took it.
    func isAwaiting(_ envelope: Envelope) -> Bool {
        guard envelope.plugin == .files, let message = try? envelope.deviceMessage(of: FilesChannel.self) else { return false }
        return switch message {
        case .listing(let listing): isLoading && listing.path == path
        case .contents(let contents): preview == nil && contents.path == previewPath
        case .failure(let failed, _): (isLoading && failed == path) || (preview == nil && failed == previewPath)
        case .chunk: false
        }
    }

    func apply(_ message: FilesChannel.DeviceMessage) {
        switch message {
        case .listing(let listing):
            self.listing = listing
            path = listing.path
            isLoading = false
            error = nil
        case .contents(let contents):
            guard contents.path == previewPath else { return }
            preview = contents
        case .chunk:
            break // routed through `receive(_:)` by the session, which asks for the next one
        case .failure(let path, let message):
            if path == download?.path {
                download = nil
                actionError = message
            } else if path == previewPath {
                previewPath = nil
                previewError = message
            } else if isLoading, path == self.path {
                isLoading = false
                error = message
            } else {
                actionError = message // e.g. a delete that failed: keep the listing visible
            }
        }
    }
}
