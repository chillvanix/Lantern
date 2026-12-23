//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import MachO
import os
import OSLog

/// Every `Lantern.log` call, from any thread, lands here first.
enum LogBuffer {
    /// The last 5,000 entries or 16 MB of text, whichever comes first: an app may print whole
    /// responses.
    static let shared = ChangeBuffer<LogEntry>(capacity: 5_000, maximumCost: 16 * 1024 * 1024) { $0.message.utf8.count + 256 }

    private static let recording = OSAllocatedUnfairLock(initialState: false)
    /// Whether Lantern runs. A build that refuses to start it shouldn't collect logs no one reads.
    static var isRecording: Bool { recording.withLock { $0 } }
    static func setRecording(_ isRecording: Bool) { recording.withLock { $0 = isRecording } }

    /// How far the system log has been read, kept across `Lantern.stop()` and `start()`.
    static let systemLogCursor = SystemLogPoller.Cursor()
    /// Subsystem of Lantern's own `os.Logger` output; skipped when capturing the system log.
    static let ownSubsystem = "dev.lantern"
}

extension ChangeBuffer<LogEntry> {
    func append(_ entry: LogEntry) { upsert(entry) }
}

actor LogsPlugin: DevicePlugin {
    nonisolated let id = PluginID.logs

    private let capturesSystemLog: Bool
    private let includesAppleSubsystems: Bool
    private var hub: Hub?
    private var tasks: [Task<Void, Never>] = []

    init(capturesSystemLog: Bool, includesAppleSubsystems: Bool) {
        self.capturesSystemLog = capturesSystemLog
        self.includesAppleSubsystems = includesAppleSubsystems
    }

    func activate(_ hub: Hub) {
        self.hub = hub
        tasks.append(Task {
            await LogBuffer.shared.forEachBatch { batch in
                await hub.send(LogsChannel.self, .append(batch))
            }
        })
        if capturesSystemLog {
            let includesApple = includesAppleSubsystems
            // OSLogStore reads are blocking and slow-ish; keep them off the cooperative pool's hot path.
            tasks.append(Task.detached(priority: .utility) {
                await SystemLogPoller(includesAppleSubsystems: includesApple).run(into: LogBuffer.shared, from: LogBuffer.systemLogCursor) {
                    await hub.hasPeers()
                }
            })
        }
    }

    func deactivate() {
        tasks.forEach { $0.cancel() }
        tasks.removeAll()
        hub = nil
    }

    func peerDidConnect(_ peer: PeerID) async {
        guard let hub else { return }
        let chunks = LogBuffer.shared.history().chunked(budget: 2 * 1024 * 1024) { $0.message.utf8.count + 256 }
        await hub.send(LogsChannel.self, .history(chunks.first ?? []), to: peer)
        for chunk in chunks.dropFirst() {
            await hub.send(LogsChannel.self, .append(chunk), to: peer)
        }
    }

    func receive(_ envelope: Envelope, from peer: PeerID) async {
        guard case .clear = try? envelope.hostMessage(of: LogsChannel.self) else { return }
        LogBuffer.shared.removeAll()
        await hub?.send(LogsChannel.self, .cleared)
    }
}

/// Tails this process's unified log (`os.Logger`, `OSLog`, `NSLog`) by polling `OSLogStore`.
struct SystemLogPoller {
    let includesAppleSubsystems: Bool
    var interval: Duration = .seconds(1)

    /// Reads only while `isWanted` says a host is connected. The cursor stays put while
    /// idle, so the first read after a host connects catches up from where it left off —
    /// nothing is lost, and an app with no Mac attached pays nothing.
    ///
    /// Entries can share a timestamp, and a burst from several threads isn't stored in
    /// timestamp order, so "everything after the last date I saw" silently drops some.
    /// Instead each read starts a little *before* the newest entry seen and skips entries
    /// already delivered, remembered by a key for as long as they can still be re-read.
    func run(into buffer: ChangeBuffer<LogEntry>, from cursor: Cursor = Cursor(), isWanted: @Sendable () async -> Bool) async {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier) else { return }
        while !Task.isCancelled {
            guard await isWanted() else {
                try? await Task.sleep(for: interval)
                continue
            }
            let from = cursor.newest.addingTimeInterval(-Self.overlap)
            if let entries = try? store.getEntries(at: store.position(date: from)) {
                for case let entry as OSLogEntryLog in entries where entry.date >= from {
                    guard cursor.advance(to: entry) else { continue }
                    guard accepts(entry) else { continue }
                    buffer.append(LogEntry(
                        date: entry.date,
                        level: LogLevel(entry.level),
                        subsystem: entry.subsystem.isEmpty ? (entry.sender == "Foundation" ? "NSLog" : entry.sender) : entry.subsystem,
                        category: entry.category,
                        message: entry.composedMessage,
                        origin: .osLog
                    ))
                }
                cursor.prune()
            }
            try? await Task.sleep(for: interval)
        }
    }

    /// How far back each read reaches to catch late-stored entries.
    private static let overlap: TimeInterval = 2

    /// The newest entry read, and the keys of those a later read can meet again.
    final class Cursor: Sendable {
        private struct State {
            var newest = ProcessClock.launchDate
            var delivered: [EntryKey: Date] = [:]
            /// The first read goes back to the app's launch and can meet very many entries, so keys
            /// are dropped on the way too, not only at the end.
            var pruneAt = Cursor.pruneStep
        }

        private static let pruneStep = 5_000
        private let state = OSAllocatedUnfairLock(initialState: State())

        var newest: Date { state.withLock { $0.newest } }

        /// `false` when the entry was delivered already.
        fileprivate func advance(to entry: OSLogEntryLog) -> Bool {
            let (key, date) = (EntryKey(entry), entry.date)
            return state.withLock { state in
                guard state.delivered.updateValue(date, forKey: key) == nil else { return false }
                state.newest = max(state.newest, date)
                if state.delivered.count >= state.pruneAt { Self.prune(&state) }
                return true
            }
        }

        func prune() {
            state.withLock { Self.prune(&$0) }
        }

        /// Forgets keys that can no longer come back in a read window.
        private static func prune(_ state: inout State) {
            let horizon = state.newest.addingTimeInterval(-SystemLogPoller.overlap * 2)
            state.delivered = state.delivered.filter { $0.value >= horizon }
            state.pruneAt = state.delivered.count + pruneStep
        }
    }

    /// Identity of a log entry across reads (OSLogEntry has no stable id).
    fileprivate struct EntryKey: Hashable, Sendable {
        let date: Date
        let thread: UInt64
        let subsystem: String
        let category: String
        let message: String

        init(_ entry: OSLogEntryLog) {
            date = entry.date
            thread = entry.threadIdentifier
            subsystem = entry.subsystem
            category = entry.category
            message = entry.composedMessage
        }
    }

    /// Filters by *who logged*, not by subsystem name: system frameworks use all kinds of
    /// subsystems (not just `com.apple.*`), but they never live inside the app bundle.
    private func accepts(_ entry: OSLogEntryLog) -> Bool {
        if entry.subsystem.hasPrefix(LogBuffer.ownSubsystem) { return false }
        if includesAppleSubsystems { return true }
        // Apple's own subsystems are noise even when the system attributes them to the app
        // (e.g. libdispatch's simulator-runtime warnings on the main thread).
        if entry.subsystem.hasPrefix("com.apple.") { return false }
        // The app's code, its embedded frameworks and SDKs — whatever subsystem they chose.
        if Self.appImages.contains(entry.sender) { return true }
        // `NSLog` is logged on the caller's behalf by Foundation, with no subsystem.
        return entry.subsystem.isEmpty && entry.category.isEmpty && entry.sender == "Foundation"
    }

    /// File names of every loaded image that lives inside the app bundle — the main
    /// executable, the `.debug.dylib` Xcode builds in Debug, embedded frameworks.
    static let appImages: Set<String> = {
        let bundlePath = URL(filePath: Bundle.main.bundlePath).resolvingSymlinksInPath().path
        var names = Set(Bundle.main.executableURL.map { [$0.lastPathComponent] } ?? [])
        for index in 0..<_dyld_image_count() {
            guard let name = _dyld_get_image_name(index) else { continue }
            let path = URL(filePath: String(cString: name)).resolvingSymlinksInPath().path
            if path.hasPrefix(bundlePath) { names.insert((path as NSString).lastPathComponent) }
        }
        return names
    }()
}

private extension LogLevel {
    init(_ level: OSLogEntryLog.Level) {
        switch level {
        case .debug: self = .debug
        case .info: self = .info
        case .notice, .undefined: self = .notice
        case .error: self = .error
        case .fault: self = .fault
        @unknown default: self = .notice
        }
    }
}
