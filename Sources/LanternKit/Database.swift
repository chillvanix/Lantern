//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

public extension PluginID {
    static let database: PluginID = "database"
}

/// The app's SQLite databases (Core Data, SwiftData, GRDB and plain SQLite files), read-only.
///
/// For a Simulator app the Mac reads the files straight from the app's container and never
/// uses this channel; it exists for apps it can't reach on disk, such as on a device. Both
/// paths share ``SQLiteReader``, so they answer the same way.
///
/// Paths are the files channel's: relative to the sandbox root, App Groups as `@group.…`.
public enum DatabaseChannel: Channel {
    public static let id = PluginID.database

    public enum HostMessage: Codable, Sendable {
        /// Finds the databases in the sandbox and App Group containers.
        case list
        case schema(path: String)
        case query(DatabaseQuery)
        /// Report changes to this database with ``DeviceMessage/changed(path:)``, until the
        /// host watches another one, sends `nil`, or disconnects. One database per host.
        case watch(path: String?)
    }

    public enum DeviceMessage: Codable, Sendable {
        case databases([DatabaseFile])
        case schema(DatabaseSchema)
        case result(QueryResult)
        /// The watched database (or its write-ahead log) changed on disk.
        case changed(path: String)
        /// A request that failed: `requestID` for a query, otherwise the path asked about.
        case failure(path: String, requestID: UUID?, message: String)
    }
}

/// A SQLite database found in the app's containers.
public struct DatabaseFile: Codable, Sendable, Hashable, Identifiable {
    public var path: String
    /// The main file's size, without its write-ahead log.
    public var size: Int64
    public var modified: Date?
    /// The `-wal` file's size, when there is one. Changes the app made recently may live
    /// only there until SQLite checkpoints; reads see them either way.
    public var walSize: Int64?
    public var id: String { path }

    public var name: String { path.split(separator: "/").last.map(String.init) ?? path }

    public init(path: String, size: Int64, modified: Date?, walSize: Int64? = nil) {
        self.path = path
        self.size = size
        self.modified = modified
        self.walSize = walSize
    }
}

public struct DatabaseSchema: Codable, Sendable, Hashable {
    public var path: String
    /// Tables and views, by name.
    public var tables: [DatabaseTable]
    /// Whether the database is in WAL mode. Without it, reading holds the app's writes back,
    /// so reads are kept short and a host shouldn't repeat them by itself.
    public var isWAL: Bool?

    public init(path: String, tables: [DatabaseTable], isWAL: Bool? = nil) {
        self.path = path
        self.tables = tables
        self.isWAL = isWAL
    }
}

public struct DatabaseTable: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable { case table, view }

    public var name: String
    public var kind: Kind
    public var columns: [DatabaseColumn]
    /// `nil` for views, and when counting took too long.
    public var rowCount: Int64?
    /// The `CREATE` statement, as stored in the database.
    public var sql: String?
    public var id: String { name }

    /// Tables SQLite, Core Data and SwiftData keep for themselves (`sqlite_sequence`,
    /// `Z_PRIMARYKEY`, `Z_METADATA`, …); the app's own entities are `Z` + name, without
    /// the underscore.
    public var isInternal: Bool { name.hasPrefix("sqlite_") || name.hasPrefix("Z_") }

    public init(name: String, kind: Kind, columns: [DatabaseColumn], rowCount: Int64?, sql: String?) {
        self.name = name
        self.kind = kind
        self.columns = columns
        self.rowCount = rowCount
        self.sql = sql
    }
}

public struct DatabaseColumn: Codable, Sendable, Hashable {
    public var name: String
    /// The declared type (`INTEGER`, `VARCHAR`, …); empty when none was declared.
    public var type: String
    public var isPrimaryKey: Bool
    public var isNullable: Bool

    public init(name: String, type: String, isPrimaryKey: Bool, isNullable: Bool) {
        self.name = name
        self.type = type
        self.isPrimaryKey = isPrimaryKey
        self.isNullable = isNullable
    }
}

/// What a database's files look like on disk, to tell that the app wrote to it.
///
/// A write changes the main file or, in WAL mode, the `-wal` file next to it; either way its
/// size or modification date moves. Comparing these is two `stat` calls, so a watcher can
/// afford to look twice a second.
public struct DatabaseFingerprint: Sendable, Hashable {
    /// How often a watcher compares fingerprints.
    public static let interval: Duration = .milliseconds(500)

    var main: FileState?
    var log: FileState?

    struct FileState: Sendable, Hashable {
        let size: Int
        let modified: Date?
    }

    public init(of url: URL) {
        main = Self.state(of: url)
        log = Self.state(of: URL(filePath: url.path + "-wal"))
    }

    private static func state(of url: URL) -> FileState? {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
        return FileState(size: (attributes[.size] as? Int) ?? 0, modified: attributes[.modificationDate] as? Date)
    }
}

/// One read-only SQL statement to run against a database.
public struct DatabaseQuery: Codable, Sendable, Hashable {
    /// Most rows one result carries.
    public static let maximumRows = 1_000
    /// Longest a statement runs before it is interrupted.
    public static let timeout: Duration = .seconds(5)
    /// The same for a database without a write-ahead log, where a reader holds the app's
    /// commits back for as long as it reads.
    public static let timeoutWithoutWAL: Duration = .seconds(1)
    /// A result stops taking rows once its values add up to about this much encoded.
    public static let maximumResultSize = 4 * 1024 * 1024
    /// Text and blobs longer than this are cut (shorter in a result with many columns);
    /// ``SQLValue`` keeps the full size.
    public static let maximumValueSize = 64 * 1024

    /// Matches the result (or failure) to this request.
    public var id: UUID
    public var path: String
    public var sql: String
    /// Clamped to `1…maximumRows`.
    public var maxRows: Int

    public init(id: UUID = UUID(), path: String, sql: String, maxRows: Int = 200) {
        self.id = id
        self.path = path
        self.sql = sql
        self.maxRows = maxRows
    }
}

public struct QueryResult: Codable, Sendable, Hashable {
    /// The ``DatabaseQuery/id`` this answers.
    public var id: UUID
    public var path: String
    public var columns: [String]
    public var rows: [[SQLValue]]
    /// The statement had more rows than the result carries (``DatabaseQuery/maxRows`` or the
    /// size limit was reached).
    public var hasMoreRows: Bool
    /// How long the statement ran, in seconds.
    public var duration: TimeInterval

    public init(id: UUID, path: String, columns: [String], rows: [[SQLValue]], hasMoreRows: Bool, duration: TimeInterval) {
        self.id = id
        self.path = path
        self.columns = columns
        self.rows = rows
        self.hasMoreRows = hasMoreRows
        self.duration = duration
    }
}

/// A value as SQLite stores it: one of its five storage classes.
///
/// On the wire it is an object like ``PlistValue``: `{"type": "integer", "value": 42}`, with
/// `{"type": "null"}` for NULL and a `totalSize` (in bytes) on text or a blob that was cut.
public enum SQLValue: Sendable, Hashable {
    case null
    case integer(Int64)
    case real(Double)
    /// `totalSize` is set when the text was cut: its full length in UTF-8 bytes.
    case text(String, totalSize: Int? = nil)
    /// `totalSize` is set when the blob was cut.
    case blob(Data, totalSize: Int? = nil)

    public enum Kind: String, Codable, Sendable, CaseIterable {
        case null, integer, real, text, blob
    }

    public var kind: Kind {
        switch self {
        case .null: .null
        case .integer: .integer
        case .real: .real
        case .text: .text
        case .blob: .blob
        }
    }

    public var isTruncated: Bool {
        switch self {
        case .text(_, let total), .blob(_, let total): total != nil
        default: false
        }
    }

    /// One line for a table cell.
    public var summary: String {
        switch self {
        case .null: "NULL"
        case .integer(let value): String(value)
        case .real(let value): String(value)
        case .text(let value, _): value
        case .blob(let data, let total): "<\(ByteCountFormatter.string(fromByteCount: Int64(total ?? data.count), countStyle: .file))>"
        }
    }
}

extension SQLValue: Codable {
    private enum CodingKeys: String, CodingKey { case type, value, totalSize }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let totalSize = try container.decodeIfPresent(Int.self, forKey: .totalSize)
        switch try container.decode(Kind.self, forKey: .type) {
        case .null: self = .null
        case .integer: self = .integer(try container.decode(Int64.self, forKey: .value))
        case .real: self = .real(try container.decode(Double.self, forKey: .value))
        case .text: self = .text(try container.decode(String.self, forKey: .value), totalSize: totalSize)
        case .blob: self = .blob(try container.decode(Data.self, forKey: .value), totalSize: totalSize)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .type)
        switch self {
        case .null: break
        case .integer(let value): try container.encode(value, forKey: .value)
        case .real(let value): try container.encode(value, forKey: .value)
        case .text(let value, let total):
            try container.encode(value, forKey: .value)
            try container.encodeIfPresent(total, forKey: .totalSize)
        case .blob(let value, let total):
            try container.encode(value, forKey: .value)
            try container.encodeIfPresent(total, forKey: .totalSize)
        }
    }
}
