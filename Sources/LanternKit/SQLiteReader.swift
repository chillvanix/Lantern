//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import SQLite3

/// Reads an app's SQLite database without being able to change it.
///
/// The app may have the same database open and be writing to it, so every call:
///
/// - opens its own connection read-only (`SQLITE_OPEN_READONLY`, then `PRAGMA query_only`),
///   refuses any statement that could write (`sqlite3_stmt_readonly`), and closes the
///   connection when it returns. A connection held open would keep the app's write-ahead log
///   from being checkpointed, and it would keep growing;
/// - waits at most a quarter of a second for the app's lock, so a write in progress costs the
///   reader the wait, never the app;
/// - stops a statement after ``DatabaseQuery/timeout`` and a result at its row and size limits.
///
/// Blocking: call it off the main thread.
public enum SQLiteReader {
    /// SQLite's files begin with these 16 bytes.
    static let header = Data("SQLite format 3\0".utf8)
    static let headerSize = header.count

    /// Whether the file starts with SQLite's header.
    public static func hasHeader(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: headerSize)) == header
    }

    // MARK: Schema

    /// The tables and views, with their columns and (for tables) row counts. `path` is what
    /// the schema is labelled with, the database's wire path.
    public static func schema(of url: URL, path: String) throws -> DatabaseSchema {
        let connection = try Connection(url: url)
        let objects = try connection.rows(
            "SELECT name, type, sql FROM sqlite_schema WHERE type IN ('table', 'view') ORDER BY name COLLATE NOCASE"
        )
        var tables = try objects.compactMap { row -> DatabaseTable? in
            guard case .text(let name, _) = row[0], case .text(let type, _) = row[1] else { return nil }
            let columns = try connection.rows("PRAGMA table_info(\(quoteIdentifier(name)))").map { column in
                DatabaseColumn(
                    name: column[1].textValue ?? "",
                    type: column[2].textValue ?? "",
                    isPrimaryKey: (column[5].integerValue ?? 0) > 0,
                    isNullable: column[3].integerValue != 1
                )
            }
            return DatabaseTable(name: name, kind: type == "view" ? .view : .table, columns: columns, rowCount: nil, sql: row[2].textValue)
        }
        // Counting reads a whole table, which takes a while on a large one. The counts share
        // one time limit; tables it doesn't reach are left without one.
        connection.startTimer()
        for index in tables.indices where tables[index].kind == .table {
            let count = try? connection.rows("SELECT count(*) FROM \(quoteIdentifier(tables[index].name))").first?.first?.integerValue
            tables[index].rowCount = count ?? nil
        }
        return DatabaseSchema(path: path, tables: tables)
    }

    // MARK: Queries

    /// Runs one read-only statement and returns its first rows.
    public static func run(_ query: DatabaseQuery, on url: URL) throws -> QueryResult {
        let started = ContinuousClock.now
        let connection = try Connection(url: url)
        let statement = try connection.prepareSingle(query.sql)
        defer { sqlite3_finalize(statement) }
        connection.startTimer()
        let columns = (0..<sqlite3_column_count(statement)).map { String(cString: sqlite3_column_name(statement, $0)) }
        let limit = min(max(query.maxRows, 1), DatabaseQuery.maximumRows)
        var rows: [[SQLValue]] = []
        var size = 0
        var hasMoreRows = false
        while try connection.step(statement) {
            guard rows.count < limit, size < DatabaseQuery.maximumResultSize else {
                hasMoreRows = true
                break
            }
            let row = Connection.values(of: statement)
            size += row.reduce(16) { $0 + $1.estimatedSize }
            rows.append(row)
        }
        return QueryResult(
            id: query.id, path: query.path, columns: columns, rows: rows, hasMoreRows: hasMoreRows,
            duration: (ContinuousClock.now - started) / .seconds(1)
        )
    }

    /// `name` as an SQL identifier: in double quotes, with inner quotes doubled.
    public static func quoteIdentifier(_ name: String) -> String {
        "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }
}

public enum SQLiteReaderError: LocalizedError, Equatable {
    case cannotOpen(String)
    case notReadOnly
    case multipleStatements
    case empty
    case timedOut
    case sqlite(String)

    public var errorDescription: String? {
        switch self {
        case .cannotOpen(let reason):
            "The database couldn't be opened: \(reason). An encrypted database (SQLCipher) can't be read."
        case .notReadOnly:
            "Lantern only reads databases: run SELECT, PRAGMA or EXPLAIN statements, not ones that change data."
        case .multipleStatements:
            "Run one statement at a time."
        case .empty:
            "There is no statement to run."
        case .timedOut:
            "The statement ran longer than \(DatabaseQuery.timeout.components.seconds) seconds and was stopped. Add a LIMIT or a WHERE clause."
        case .sqlite(let message):
            message
        }
    }
}

// MARK: - Connection

/// One read-only connection, closed when released.
private final class Connection {
    let handle: OpaquePointer
    /// Read by the progress handler to interrupt a statement that runs too long.
    private let deadline: Deadline

    final class Deadline {
        /// `nil` until ``Connection/startTimer()``: opening and Lantern's own lookups aren't limited.
        var instant: ContinuousClock.Instant?
        var hasPassed: Bool { instant.map { ContinuousClock.now >= $0 } ?? false }
    }

    init(url: URL) throws {
        do {
            handle = try Self.open(url.path, flags: SQLITE_OPEN_READONLY)
        } catch let error where !FileManager.default.fileExists(atPath: url.path + "-wal") {
            // A database in WAL mode that no one has open has no `-wal` and `-shm` files, and
            // a read-only connection can't create them: the app has quit or crashed, say.
            // With no `-wal`, every committed change is in the main file, so it is read as
            // an immutable file instead. Should the app open it meanwhile, a read can fail
            // or see an older state, never change it.
            guard let uri = Self.immutableURI(url) else { throw error }
            handle = try Self.open(uri, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI)
        }
        deadline = Deadline()
        sqlite3_busy_timeout(handle, 250)
        sqlite3_exec(handle, "PRAGMA query_only = 1", nil, nil, nil)
        sqlite3_progress_handler(handle, 1_000, { context in
            guard let context else { return 0 }
            return Unmanaged<Deadline>.fromOpaque(context).takeUnretainedValue().hasPassed ? 1 : 0
        }, Unmanaged.passUnretained(deadline).toOpaque())
    }

    /// Opens a connection and reads the schema, which tells an encrypted or damaged file
    /// (or one SQLite can't open read-only) from a database.
    private static func open(_ filename: String, flags: Int32) throws -> OpaquePointer {
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(filename, &handle, flags | SQLITE_OPEN_NOMUTEX, nil)
        guard status == SQLITE_OK, let handle,
              sqlite3_exec(handle, "SELECT count(*) FROM sqlite_schema", nil, nil, nil) == SQLITE_OK else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? String(cString: sqlite3_errstr(status))
            sqlite3_close_v2(handle)
            throw SQLiteReaderError.cannotOpen(message)
        }
        return handle
    }

    /// `file:///…?immutable=1`, with the path percent-encoded as SQLite's URIs expect.
    private static func immutableURI(_ url: URL) -> String? {
        var components = URLComponents()
        components.scheme = "file"
        components.path = url.path
        components.percentEncodedQuery = "immutable=1"
        return components.string
    }

    deinit {
        sqlite3_close_v2(handle)
    }

    /// Statements stepped from now on are interrupted after ``DatabaseQuery/timeout``.
    func startTimer() {
        deadline.instant = .now + DatabaseQuery.timeout
    }

    /// Prepares `sql`, which must hold exactly one statement, and only one that reads.
    func prepareSingle(_ sql: String) throws -> OpaquePointer {
        var statement: OpaquePointer?
        var tail: UnsafePointer<CChar>?
        let rest: String = try sql.withCString { text in
            let status = sqlite3_prepare_v2(handle, text, -1, &statement, &tail)
            guard status == SQLITE_OK else { throw error(status) }
            return tail.map { String(cString: $0) } ?? ""
        }
        guard let statement else { throw SQLiteReaderError.empty }
        // What follows the first statement may only be whitespace and comments, which
        // prepare to no statement at all.
        var next: OpaquePointer?
        let following = rest.withCString { sqlite3_prepare_v2(handle, $0, -1, &next, nil) }
        if following != SQLITE_OK || next != nil {
            sqlite3_finalize(next)
            sqlite3_finalize(statement)
            throw SQLiteReaderError.multipleStatements
        }
        guard sqlite3_stmt_readonly(statement) != 0 else {
            sqlite3_finalize(statement)
            throw SQLiteReaderError.notReadOnly
        }
        return statement
    }

    /// Advances to the next row; `false` when there are no more.
    func step(_ statement: OpaquePointer) throws -> Bool {
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        case let status: throw error(status)
        }
    }

    /// Every row of a statement that Lantern itself writes (schema lookups).
    func rows(_ sql: String) throws -> [[SQLValue]] {
        let statement = try prepareSingle(sql)
        defer { sqlite3_finalize(statement) }
        var rows: [[SQLValue]] = []
        while try step(statement) {
            rows.append(Self.values(of: statement))
        }
        return rows
    }

    static func values(of statement: OpaquePointer) -> [SQLValue] {
        (0..<sqlite3_column_count(statement)).map { value(of: statement, column: $0) }
    }

    private static func value(of statement: OpaquePointer, column: Int32) -> SQLValue {
        let limit = DatabaseQuery.maximumValueSize
        switch sqlite3_column_type(statement, column) {
        case SQLITE_INTEGER:
            return .integer(sqlite3_column_int64(statement, column))
        case SQLITE_FLOAT:
            return .real(sqlite3_column_double(statement, column))
        case SQLITE_TEXT:
            let count = Int(sqlite3_column_bytes(statement, column))
            guard let bytes = sqlite3_column_text(statement, column) else { return .text("") }
            let buffer = UnsafeBufferPointer(start: bytes, count: count)
            guard count > limit else { return .text(String(decoding: buffer, as: UTF8.self)) }
            // Cut before a character that would be split.
            var end = limit
            while end > 0, buffer[end] & 0b1100_0000 == 0b1000_0000 { end -= 1 }
            return .text(String(decoding: UnsafeBufferPointer(rebasing: buffer[..<end]), as: UTF8.self), totalSize: count)
        case SQLITE_BLOB:
            let count = Int(sqlite3_column_bytes(statement, column))
            guard let bytes = sqlite3_column_blob(statement, column) else { return .blob(Data()) }
            let data = Data(bytes: bytes, count: min(count, limit))
            return count > limit ? .blob(data, totalSize: count) : .blob(data)
        default:
            return .null
        }
    }

    private func error(_ status: Int32) -> SQLiteReaderError {
        if status == SQLITE_INTERRUPT, deadline.hasPassed { return .timedOut }
        if status == SQLITE_READONLY { return .notReadOnly }
        return .sqlite(String(cString: sqlite3_errmsg(handle)))
    }
}

extension SQLValue {
    var textValue: String? {
        if case .text(let value, _) = self { value } else { nil }
    }

    var integerValue: Int64? {
        if case .integer(let value) = self { value } else { nil }
    }

    /// Roughly what the value adds to an encoded result.
    var estimatedSize: Int {
        switch self {
        case .null, .integer, .real: 32
        case .text(let value, _): 32 + value.utf8.count
        case .blob(let data, _): 32 + data.count * 4 / 3
        }
    }
}
