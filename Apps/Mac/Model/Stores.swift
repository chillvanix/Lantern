//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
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
    private var log = TransactionLog()

    var transactions: [HTTPTransaction] { log.transactions }
    var failedCount: Int { transactions.count { $0.isFailure } }
    var pendingCount: Int { transactions.count { $0.state == .pending } }
    var totalBytes: Int { transactions.reduce(0) { $0 + $1.responseSize } }

    func apply(_ message: NetworkChannel.DeviceMessage) {
        switch message {
        case .history(let all):
            log.apply(all) // merges: after a reconnect this Mac may hold more than the app does
        case .update(let batch):
            log.apply(batch)
        case .cleared:
            log.clear()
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
    private(set) var download: FileDownload?
    /// Deletes the app hasn't answered: a failure names only the path, which may be previewed too.
    private var pendingDeletes: Set<String> = []
    /// A delete or download failed: told in an alert, not over the listing. Set by the session.
    @ObservationIgnored var onActionError: (String) -> Void = { _ in }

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

    func beginDelete(_ path: String) {
        pendingDeletes.insert(path)
    }

    /// The file couldn't be asked for at all.
    func failPreview(_ path: String, _ reason: String) {
        previewPath = nil
        preview = nil
        previewError = reason
    }

    /// Returns whether the download started.
    func beginDownload(_ path: String, to destination: URL) -> Bool {
        guard download == nil else {
            onActionError("Another file is still being saved. Try again once it's done.")
            return false
        }
        do {
            download = try FileDownload(path: path, destination: destination)
            return true
        } catch {
            onActionError("Couldn't create \(destination.lastPathComponent): \(error.localizedDescription)")
            return false
        }
    }

    /// Appends a chunk; returns the offset to ask for next, or `nil` when done (or failed).
    func receive(_ chunk: FileChunk) -> Int64? {
        guard var current = download, current.isExpecting(chunk) else { return nil }
        do {
            let progress = try current.receive(chunk)
            download = current
            if case .next(let offset) = progress { return offset }
            download = nil
        } catch {
            failDownload("Couldn't save \(current.destination.lastPathComponent): \(error.localizedDescription)")
        }
        return nil
    }

    private func failDownload(_ message: String) {
        download?.discard()
        download = nil
        onActionError(message)
    }

    /// The app is gone, and with it every answer still on its way.
    func connectionLost(appName: String) {
        if let download {
            failDownload("\(appName) disconnected before \(download.destination.lastPathComponent) was saved.")
        }
        pendingDeletes = []
        if isLoading {
            isLoading = false
            if listing?.path != path {
                listing = nil // The rows of another folder, under this one's name.
                error = "\(appName) disconnected."
            }
        }
        if let previewPath, preview == nil { failPreview(previewPath, "\(appName) disconnected.") }
    }

    /// Whether the envelope answers what the window itself is waiting for: the folder it is
    /// loading, the file it is previewing, the next part of one it is saving or why it couldn't
    /// delete one. Such an answer reaches the window even when a request (an agent's) asked the
    /// same question and took it.
    func isAwaiting(_ envelope: Envelope) -> Bool {
        guard envelope.plugin == .files, let message = try? envelope.deviceMessage(of: FilesChannel.self) else { return false }
        return switch message {
        case .listing(let listing): isLoading && listing.path == path
        case .contents(let contents): preview == nil && contents.path == previewPath
        case .failure(let failed, _):
            (isLoading && failed == path) || (preview == nil && failed == previewPath) || pendingDeletes.contains(failed)
        case .chunk(let chunk): download?.isExpecting(chunk) ?? false
        }
    }

    func apply(_ message: FilesChannel.DeviceMessage) {
        switch message {
        case .listing(let listing):
            // A delete is answered with the folder the item was in.
            pendingDeletes = pendingDeletes.filter { ($0 as NSString).deletingLastPathComponent != listing.path }
            // Not every listing was asked for from here: the app sends its root when it connects,
            // again after a reconnect, and a deleted item's folder. None of them moves the window.
            guard listing.path == path else { return }
            self.listing = listing
            isLoading = false
            error = nil
        case .contents(let contents):
            guard contents.path == previewPath else { return }
            preview = contents
        case .chunk:
            break // routed through `receive(_:)` by the session, which asks for the next one
        case .failure(let path, let message):
            if pendingDeletes.remove(path) != nil {
                onActionError(message)
            } else if path == download?.path {
                failDownload(message)
            } else if path == previewPath, preview == nil {
                previewPath = nil
                previewError = message
            } else if isLoading, path == self.path {
                isLoading = false
                listing = nil
                error = message
            } else {
                onActionError(message)
            }
        }
    }
}
