//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Where a session's SQLite databases are read from.
///
/// Two ways, with the same answers (both read with ``SQLiteReader``):
///
/// - ``ContainerDatabases``: a Simulator app's container is on the Mac's own disk, so the Mac
///   reads the files itself. Nothing runs in the app; it works for apps without the SDK and
///   after the app quit or crashed.
/// - ``AppDatabases``: anywhere else (a device), the app's SDK reads them and answers over the
///   `database` channel.
@MainActor
public protocol DatabaseSource {
    /// Says where the databases come from, for the window: "Simulator container", "the app".
    var origin: DatabaseOrigin { get }
    func databases() async throws -> [DatabaseFile]
    func schema(of path: String) async throws -> DatabaseSchema
    func run(_ query: DatabaseQuery) async throws -> QueryResult
    /// Yields each time the database changes on disk, until the stream is dropped, or the app
    /// that reports changes disconnects (the stream then finishes).
    func changes(of path: String) -> AsyncStream<Void>
}

public enum DatabaseOrigin: Sendable, Hashable {
    /// Read by the Mac from the Simulator container.
    case container
    /// Read by the app's SDK.
    case app
}

public enum DatabaseSources {
    /// The source for an app, or `nil` with the reason there is none.
    ///
    /// The container wins whenever the Mac can see it: it needs nothing from the app, and no
    /// code runs in the app's process.
    @MainActor
    public static func source(
        for info: AppInfo, connection: any AppConnection, groupContainers: [String: URL] = [:],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> Result<any DatabaseSource, Unavailable> {
        if info.isSimulator, fileExists(info.sandboxPath) {
            let roots = SandboxRoots(sandbox: URL(filePath: info.sandboxPath, directoryHint: .isDirectory), groupContainers: groupContainers)
            return .success(ContainerDatabases(roots: roots))
        }
        guard info.plugins.contains(.database) else {
            return .failure(info.isSimulator ? .containerMissing : .pluginMissing)
        }
        return .success(AppDatabases(connection: connection))
    }

    public enum Unavailable: LocalizedError, Sendable, Hashable {
        /// A Simulator app whose container isn't on this Mac (the app was deleted, say).
        case containerMissing
        /// The app's SDK predates the database browser, or the app turned it off.
        case pluginMissing

        public var errorDescription: String? {
            switch self {
            case .containerMissing:
                "The app's container isn't on this Mac any more, so its databases can't be read. Run the app again."
            case .pluginMissing:
                "This app's Lantern SDK can't read databases: update it to 0.6 or later, and keep `.database` in "
                    + "`features`. Apps in a Simulator are read without it."
            }
        }
    }

    /// Parses `simctl get_app_container <device> <app> groups`: one `<group id>\t<path>` per line.
    public static func parseGroupContainers(_ output: String) -> [String: URL] {
        var groups: [String: URL] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(maxSplits: 1, whereSeparator: \.isWhitespace)
            guard parts.count == 2 else { continue }
            let path = parts[1].trimmingCharacters(in: .whitespaces)
            guard path.hasPrefix("/") else { continue }
            groups[String(parts[0])] = URL(filePath: path, directoryHint: .isDirectory)
        }
        return groups
    }

    /// What the window runs when a table is picked: its rows in the order they're stored.
    public static func browseQuery(for table: String, limit: Int = 200) -> String {
        "SELECT * FROM \(SQLiteReader.quoteIdentifier(table)) LIMIT \(limit)"
    }
}

/// Reads a Simulator app's databases from its container on the Mac's disk.
public struct ContainerDatabases: DatabaseSource {
    public let roots: SandboxRoots
    public var origin: DatabaseOrigin { .container }

    public init(roots: SandboxRoots) {
        self.roots = roots
    }

    // The reads block, so they run on the reader's queue, never on the main thread.

    public func databases() async throws -> [DatabaseFile] {
        let roots = roots
        return try await SQLiteReader.perform { roots.findDatabases() }
    }

    public func schema(of path: String) async throws -> DatabaseSchema {
        let roots = roots
        return try await SQLiteReader.perform { try SQLiteReader.schema(of: roots.resolve(path).url, path: path) }
    }

    public func run(_ query: DatabaseQuery) async throws -> QueryResult {
        let roots = roots
        return try await SQLiteReader.perform { try SQLiteReader.run(query, on: roots.resolve(query.path).url) }
    }

    /// Compares the files' size and date twice a second (``DatabaseFingerprint``).
    public func changes(of path: String) -> AsyncStream<Void> {
        guard let url = try? roots.resolve(path).url else { return AsyncStream { $0.finish() } }
        return AsyncStream { continuation in
            let watcher = Task.detached {
                var last = DatabaseFingerprint(of: url)
                while !Task.isCancelled {
                    try? await Task.sleep(for: DatabaseFingerprint.interval)
                    let now = DatabaseFingerprint(of: url)
                    guard now != last else { continue }
                    last = now
                    continuation.yield()
                }
            }
            continuation.onTermination = { _ in watcher.cancel() }
        }
    }
}

/// Asks the app's SDK to read its databases.
public struct AppDatabases: DatabaseSource {
    public let connection: any AppConnection
    public var origin: DatabaseOrigin { .app }

    public init(connection: any AppConnection) {
        self.connection = connection
    }

    public func databases() async throws -> [DatabaseFile] {
        try await connection.request(DatabaseChannel.self, .list, delivery: .exclusive, timeout: Self.timeout) { message in
            if case .databases(let files) = message { files } else { nil }
        }
    }

    public func schema(of path: String) async throws -> DatabaseSchema {
        try await connection.request(DatabaseChannel.self, .schema(path: path), delivery: .exclusive, timeout: Self.timeout) { message in
            switch message {
            case .schema(let schema) where schema.path == path: return schema
            case .failure(path, nil, let reason): throw SessionError.refused(reason)
            default: return nil
            }
        }
    }

    public func run(_ query: DatabaseQuery) async throws -> QueryResult {
        try await connection.request(DatabaseChannel.self, .query(query), delivery: .exclusive, timeout: Self.timeout) { message in
            switch message {
            case .result(let result) where result.id == query.id: return result
            case .failure(_, query.id, let reason): throw SessionError.refused(reason)
            default: return nil
            }
        }
    }

    /// Asks the app to watch the database and listens for its `changed` messages. When the
    /// stream is dropped the app is told to stop; when the app disconnects the stream finishes.
    public func changes(of path: String) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let watch = DatabaseWatch(connection: connection)
        let changed: (DatabaseChannel.DeviceMessage) -> Bool = { message in
            guard case .changed(path) = message else { return false }
            continuation.yield()
            return true
        }
        watch.listener = connection.replies.listen(DatabaseChannel.self, onEnd: { continuation.finish() }, changed)
        guard connection.isReachable, let start = try? Envelope(DatabaseChannel.self, host: .watch(path: path)) else {
            watch.stop()
            continuation.finish()
            return stream
        }
        connection.deliver(start)
        continuation.onTermination = { _ in Task { @MainActor in watch.stop() } }
        return stream
    }

    /// A statement may run for ``DatabaseQuery/timeout`` (counting rows for a schema too), and
    /// its result still has to cross the connection.
    static let timeout: Duration = .seconds(20)
}

// MARK: - Copying results

extension QueryResult {
    /// Tab-separated, with a header line: pastes into a spreadsheet as columns. Tabs and line
    /// breaks inside values become spaces, so every row stays one line.
    public func tabSeparated() -> String {
        let lines = [columns] + rows.map { $0.map(\.plainText) }
        return lines.map { $0.map { String($0.map { $0.isNewline || $0 == "\t" ? " " : $0 }) }.joined(separator: "\t") }.joined(separator: "\n")
    }

    /// An array of objects keyed by column name. Blobs are base64; NaN and infinities, which
    /// JSON has no numbers for, are strings. A name that repeats (two joined tables' `id`) is
    /// numbered: `id`, `id (2)`.
    public func json() -> String {
        var names: [String] = []
        for column in columns {
            var name = column
            var count = 1
            while names.contains(name) {
                count += 1
                name = "\(column) (\(count))"
            }
            names.append(name)
        }
        let objects = rows.map { row in
            Dictionary(zip(names, row.map(\.jsonObject)), uniquingKeysWith: { first, _ in first })
        }
        let data = (try? JSONSerialization.data(withJSONObject: objects, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}

extension SQLValue {
    /// The value as text for copying: NULL is empty, a blob is base64.
    public var plainText: String {
        switch self {
        case .null: ""
        case .integer(let value): String(value)
        case .real(let value): String(value)
        case .text(let value, _): value
        case .blob(let data, _): data.base64EncodedString()
        }
    }

    var jsonObject: Any {
        switch self {
        case .null: NSNull()
        case .integer(let value): value
        case .real(let value): value.isFinite ? value : String(value)
        case .text(let value, _): value
        case .blob(let data, _): data.base64EncodedString()
        }
    }
}

/// One `watch` the app was sent: ends the listener and tells the app to stop.
@MainActor
private final class DatabaseWatch {
    let connection: any AppConnection
    var listener: UUID?

    init(connection: any AppConnection) {
        self.connection = connection
    }

    func stop() {
        guard let listener else { return }
        self.listener = nil
        connection.replies.stopListening(listener)
        if connection.isReachable, let stop = try? Envelope(DatabaseChannel.self, host: .watch(path: nil)) {
            connection.deliver(stop)
        }
    }
}
