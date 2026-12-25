//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import os
import SQLite3

/// Reads an app's SQLite database without being able to change it.
///
/// The app may have the same database open and be writing to it, so every call:
///
/// - opens its own connection, one that can't write (``Reader`` says how), refuses any statement
///   that could (`sqlite3_stmt_readonly`), and closes the connection when it returns. A connection held open would keep the app's write-ahead log
///   from being checkpointed, and it would keep growing;
/// - waits at most a quarter of a second for the app's lock, and stops a statement after
///   ``DatabaseQuery/timeout``, a result at its row and size limits;
/// - keeps reads short on a database without a write-ahead log (``DatabaseQuery/timeoutWithoutWAL``):
///   there a reader holds a lock the app's next commit has to wait for, or fails on;
/// - refuses `ATTACH` (it would reach a file outside the app's containers), pragmas that change a
///   setting (some are process-wide: `soft_heap_limit` would shrink the app's own SQLite caches),
///   and values over ``maximumValueLength``, so a statement like `printf('%.*c', 300000000, 'x')`
///   can't make the app allocate that much.
///
/// The functions block; ``perform(_:)`` runs one on the reader's own queue.
public enum SQLiteReader {
    /// The longest string or blob a statement may read or build (`SQLITE_LIMIT_LENGTH`). High
    /// enough for the blobs apps store (SQLite keeps it to 1 GB by default), low enough that a
    /// statement can't make the app allocate gigabytes.
    public static let maximumValueLength = 128 * 1024 * 1024
    /// The time all row counts of one schema share; a table not counted by then has no count.
    public static let countingBudget: Duration = .seconds(1)
    /// The same without a write-ahead log, where counting holds the app's writes back.
    public static let countingBudgetWithoutWAL: Duration = .milliseconds(100)

    /// Whose process reads the database.
    public enum Reader: Sendable {
        /// The app itself, through the SDK.
        ///
        /// A database without a write-ahead log is then opened with `SQLITE_OPEN_READWRITE` and
        /// kept from writing by `PRAGMA query_only`, the authorizer and `sqlite3_stmt_readonly`.
        /// Opened with `SQLITE_OPEN_READONLY`, it would break the app: while such a connection
        /// reads, a write by the app's own connection fails at once with `SQLITE_IOERR_LOCK`
        /// ("disk I/O error"), which its busy timeout doesn't cover. This way it waits as usual.
        case app
        /// Another process: the Mac reading a Simulator app's container.
        case otherProcess
    }

    /// Pragmas that may be given an argument: they only read (`table_info(name)`, …). Any other
    /// pragma with a value sets something, and is refused.
    static let pragmasTakingArguments: Set<String> = [
        "table_info", "table_xinfo", "table_list", "index_info", "index_xinfo", "index_list",
        "foreign_key_list", "foreign_key_check", "integrity_check", "quick_check",
    ]

    /// Where reads run. Reads block for up to ``DatabaseQuery/timeout``; here they hold threads of
    /// Lantern's own instead of threads from Swift's shared pool, which in the inspected app is
    /// the app's too. Concurrent, so a long statement doesn't hold up others (another session's,
    /// an agent's).
    private static let queue = DispatchQueue(label: "dev.lantern.sqlite-reader", qos: .utility, attributes: .concurrent)

    /// Runs a blocking read on the reader's queue.
    public static func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { continuation.resume(with: Result { try work() }) }
        }
    }

    /// SQLite's files begin with these 16 bytes.
    static let header = Data("SQLite format 3\0".utf8)
    static let headerSize = header.count

    /// Whether the file starts with SQLite's header.
    public static func hasHeader(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: headerSize)) == header
    }

    /// Whether the database is in WAL mode, which its header records (bytes 18 and 19 are 2).
    static func isWAL(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        guard let header = try? handle.read(upToCount: 20), header.count == 20 else { return false }
        return header[header.startIndex + 18] == 2 && header[header.startIndex + 19] == 2
    }

    // MARK: Schema

    /// The tables and views, with their columns and (for tables) row counts. `path` is what
    /// the schema is labelled with, the database's wire path.
    public static func schema(of url: URL, path: String, reader: Reader = .otherProcess) throws -> DatabaseSchema {
        let connection = try Connection(url: url, reader: reader)
        let objects = try connection.rows(
            "SELECT name, type, sql FROM sqlite_schema WHERE type IN ('table', 'view') ORDER BY name COLLATE NOCASE"
        )
        var tables = objects.compactMap { row -> DatabaseTable? in
            guard case .text(let name, _) = row[0], case .text(let type, _) = row[1] else { return nil }
            // A view over a dropped table, or a virtual table whose module isn't here, can't be
            // described; it's listed without columns rather than failing the whole schema.
            let info = (try? connection.rows("PRAGMA table_info(\(quoteIdentifier(name)))")) ?? []
            let columns = info.map { column in
                DatabaseColumn(
                    name: column[1].textValue ?? "",
                    type: column[2].textValue ?? "",
                    isPrimaryKey: (column[5].integerValue ?? 0) > 0,
                    isNullable: column[3].integerValue != 1
                )
            }
            return DatabaseTable(name: name, kind: type == "view" ? .view : .table, columns: columns, rowCount: nil, sql: row[2].textValue)
        }
        // Counting reads a whole table, which takes a while on a large one (a million rows: about
        // 40 ms on a Mac). The counts share one time limit; tables it doesn't reach have none.
        connection.startTimer(connection.isWAL ? countingBudget : countingBudgetWithoutWAL)
        for index in tables.indices where tables[index].kind == .table {
            guard !connection.isOutOfTime else { break }
            let count = try? connection.rows("SELECT count(*) FROM \(quoteIdentifier(tables[index].name))").first?.first?.integerValue
            tables[index].rowCount = count ?? nil
        }
        return DatabaseSchema(path: path, tables: tables, isWAL: connection.isWAL)
    }

    // MARK: Queries

    /// Runs one read-only statement and returns its first rows.
    public static func run(_ query: DatabaseQuery, on url: URL, reader: Reader = .otherProcess) throws -> QueryResult {
        let started = ContinuousClock.now
        let connection = try Connection(url: url, reader: reader)
        let statement = try connection.prepareSingle(query.sql)
        defer { sqlite3_finalize(statement) }
        connection.startTimer(connection.isWAL ? DatabaseQuery.timeout : DatabaseQuery.timeoutWithoutWAL)
        let columns = (0..<sqlite3_column_count(statement)).map { String(cString: sqlite3_column_name(statement, $0)) }
        let limit = min(max(query.maxRows, 1), DatabaseQuery.maximumRows)
        // Wide results get shorter values, so that one row (up to 2,000 columns) stays a small
        // part of the result, whatever its values hold.
        let valueLimit = min(DatabaseQuery.maximumValueSize, max(1_024, DatabaseQuery.maximumResultSize / max(columns.count, 1) / 8))
        var rows: [[SQLValue]] = []
        var size = 0
        var hasMoreRows = false
        while try connection.step(statement) {
            guard rows.count < limit, size < DatabaseQuery.maximumResultSize else {
                hasMoreRows = true
                break
            }
            let row = Connection.values(of: statement, valueLimit: valueLimit)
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
    /// `isWAL: false`: the shorter limit for a database without a write-ahead log.
    case timedOut(isWAL: Bool)
    case notAllowed
    case tooBig
    /// The app is in the middle of a write, or a crash cut one short.
    case writeInProgress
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
        case .timedOut(isWAL: true):
            "The statement ran longer than \(DatabaseQuery.timeout.components.seconds) seconds and was stopped. Add a LIMIT or a WHERE clause."
        case .timedOut(isWAL: false):
            "The statement ran longer than \(DatabaseQuery.timeoutWithoutWAL.components.seconds) second and was stopped. This database has "
                + "no write-ahead log, so while Lantern reads it the app can't save; reads are kept short. Add a LIMIT or a WHERE clause."
        case .notAllowed:
            "That isn't allowed: Lantern reads only the database you picked (no ATTACH) and changes no settings (no pragma with a value)."
        case .tooBig:
            "The statement reads or builds a value over \(SQLiteReader.maximumValueLength / 1_048_576) MB, which Lantern doesn't allow."
        case .writeInProgress:
            "The app is saving to this database, or a crash cut a save short. Try again once the app has used the database."
        case .sqlite(let message):
            message
        }
    }
}

// MARK: - Connection

/// One read-only connection, closed when released.
///
/// Not `Sendable`, on purpose: each read creates its own connection and uses it on one thread
/// (a block on the reader's queue) from open to close, so nothing about it is ever shared. The
/// progress and authorizer callbacks run on that same thread, inside `sqlite3_step`/`prepare`.
private final class Connection {
    let handle: OpaquePointer
    /// Read by the progress handler to interrupt a statement that runs too long.
    private let deadline: Deadline
    private let interrupter = Interrupter()

    final class Deadline {
        /// `nil` until ``Connection/startTimer()``: opening and Lantern's own lookups aren't limited.
        var instant: ContinuousClock.Instant?
        var hasPassed: Bool { instant.map { ContinuousClock.now >= $0 } ?? false }
    }

    /// Interrupts the connection from another thread once its time is up. The progress handler
    /// alone isn't enough: SQLite runs `SELECT count(*) FROM t` as a single step that reads the
    /// whole table without calling it.
    private final class Interrupter: Sendable {
        private let handle = OSAllocatedUnfairLock<OpaquePointer?>(uncheckedState: nil)

        func interrupt(_ connection: OpaquePointer, after limit: Duration) {
            handle.withLockUnchecked { $0 = connection }
            let milliseconds = Int((limit / .milliseconds(1)).rounded(.up))
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + .milliseconds(milliseconds)) { [self] in
                // Under the lock, so the connection can't be closed meanwhile.
                handle.withLockUnchecked { if let connection = $0 { sqlite3_interrupt(connection) } }
            }
        }

        func connectionWillClose() {
            handle.withLockUnchecked { $0 = nil }
        }
    }

    /// The database records it is in WAL mode; reads are then kept apart from the app's writes.
    let isWAL: Bool

    init(url: URL, reader: SQLiteReader.Reader) throws {
        deadline = Deadline()
        isWAL = SQLiteReader.isWAL(url)
        handle = try Self.openReadOnly(url, isWAL: isWAL, reader: reader)
        sqlite3_exec(handle, "PRAGMA query_only = 1", nil, nil, nil)
        sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, Int32(SQLiteReader.maximumValueLength))
        sqlite3_set_authorizer(handle, { _, action, name, value, _, _ in
            switch action {
            case SQLITE_ATTACH, SQLITE_DETACH:
                return SQLITE_DENY
            case SQLITE_PRAGMA:
                // Reading a pragma is fine; setting one isn't, except the few that take a table
                // or index name to describe.
                guard value != nil else { return SQLITE_OK }
                let pragma = name.map { String(cString: $0).lowercased() } ?? ""
                return SQLiteReader.pragmasTakingArguments.contains(pragma) ? SQLITE_OK : SQLITE_DENY
            default:
                return SQLITE_OK
            }
        }, nil)
        sqlite3_progress_handler(handle, 1_000, { context in
            guard let context else { return 0 }
            return Unmanaged<Deadline>.fromOpaque(context).takeUnretainedValue().hasPassed ? 1 : 0
        }, Unmanaged.passUnretained(deadline).toOpaque())
    }

    /// Opens `url` read-only. One case needs another way in: a WAL database that no one has
    /// open has no `-wal` and `-shm` files, and a read-only connection can't create them (the app
    /// has quit or crashed, say). With no `-wal`, every committed change is in the main file, so
    /// it is read as an immutable file. Only then: a lock the app holds is waited for (``open``),
    /// never read around, which could show a transaction half-written.
    private static func openReadOnly(_ url: URL, isWAL: Bool, reader: SQLiteReader.Reader) throws -> OpaquePointer {
        // `SQLITE_OPEN_READWRITE` without `CREATE`: see `SQLiteReader.Reader.app`.
        let flags = reader == .app && !isWAL ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY
        if flags == SQLITE_OPEN_READWRITE { try waitForJournal(of: url) }
        switch open(url.path, flags: flags) {
        case .success(let handle):
            return handle
        case .failure(let failure) where failure.status == SQLITE_CANTOPEN && isWAL && isClosed(url):
            guard let uri = immutableURI(url) else { throw failure.error }
            return try open(uri, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_URI).mapError(\.error).get()
        case .failure(let failure):
            throw failure.error
        }
    }

    /// Waits for a transaction under way to end, and refuses if it doesn't.
    ///
    /// A connection that may write also rolls back a "hot" journal, one a crash left behind.
    /// That's the app's to do, not Lantern's; and an app that brings its own copy of SQLite holds
    /// locks the system's copy can't see, so its open transaction would look like such a crash.
    private static func waitForJournal(of url: URL) throws {
        let deadline = ContinuousClock.now + .milliseconds(lockWait)
        while hasActiveJournal(url) {
            guard ContinuousClock.now < deadline else { throw SQLiteReaderError.writeInProgress }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    /// Whether the rollback journal holds a transaction. A finished one is deleted, emptied or
    /// starts with zeros, depending on the journal mode.
    private static func hasActiveJournal(_ url: URL) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: url.path + "-journal") else { return false }
        defer { try? handle.close() }
        return (try? handle.read(upToCount: 1))?.first ?? 0 != 0
    }

    /// How long to wait for the app's lock, in milliseconds.
    private static let lockWait = 250

    private struct OpenFailure: Error {
        /// SQLite's primary result code (`SQLITE_CANTOPEN`, `SQLITE_BUSY`, …).
        let status: Int32
        let error: SQLiteReaderError
    }

    /// Opens a connection and reads the schema, which tells an encrypted or damaged file (or one
    /// SQLite can't open read-only) from a database. The lock wait is set first, so a lock the
    /// app holds right now is waited for, not mistaken for a file that can't be opened.
    private static func open(_ filename: String, flags: Int32) -> Result<OpaquePointer, OpenFailure> {
        var handle: OpaquePointer?
        let status = sqlite3_open_v2(filename, &handle, flags | SQLITE_OPEN_NOMUTEX, nil)
        if let handle { sqlite3_busy_timeout(handle, Int32(lockWait)) }
        guard status == SQLITE_OK, let handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? String(cString: sqlite3_errstr(status))
            sqlite3_close_v2(handle)
            return .failure(OpenFailure(status: status & 0xFF, error: .cannotOpen(message)))
        }
        let probe = sqlite3_exec(handle, "SELECT count(*) FROM sqlite_schema", nil, nil, nil)
        guard probe == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(handle))
            sqlite3_close_v2(handle)
            // Busy is the app's lock outlasting the wait: an error to show, not a broken file.
            return .failure(OpenFailure(status: probe & 0xFF, error: probe & 0xFF == SQLITE_BUSY ? .sqlite(message) : .cannotOpen(message)))
        }
        return .success(handle)
    }

    /// Whether no connection can have the database open: no `-wal` (WAL connections keep it)
    /// and no `-journal` (a hot one holds changes a crash left half-written).
    private static func isClosed(_ url: URL) -> Bool {
        !FileManager.default.fileExists(atPath: url.path + "-wal") && !FileManager.default.fileExists(atPath: url.path + "-journal")
    }

    /// `file:///…?immutable=1`, with the path percent-encoded as SQLite's URIs expect.
    private static func immutableURI(_ url: URL) -> String? {
        var components = URLComponents()
        components.scheme = "file"
        components.path = url.path
        components.percentEncodedQuery = "immutable=1"
        return components.string
    }

    /// `close_v2`, not `close`: a statement the caller hasn't finalized yet (Swift may release
    /// the connection before a `defer` that finalizes runs) keeps the connection alive until it
    /// is, instead of the close failing and leaking it.
    deinit {
        interrupter.connectionWillClose()
        sqlite3_close_v2(handle)
    }

    /// Statements stepped from now on are interrupted after `limit`.
    func startTimer(_ limit: Duration = DatabaseQuery.timeout) {
        deadline.instant = .now + limit
        interrupter.interrupt(handle, after: limit)
    }

    var isOutOfTime: Bool { deadline.hasPassed }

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

    static func values(of statement: OpaquePointer, valueLimit: Int = DatabaseQuery.maximumValueSize) -> [SQLValue] {
        (0..<sqlite3_column_count(statement)).map { value(of: statement, column: $0, limit: valueLimit) }
    }

    private static func value(of statement: OpaquePointer, column: Int32, limit: Int) -> SQLValue {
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
        if status == SQLITE_INTERRUPT, deadline.hasPassed { return .timedOut(isWAL: isWAL) }
        if status == SQLITE_READONLY { return .notReadOnly }
        if status == SQLITE_AUTH { return .notAllowed }
        if status == SQLITE_TOOBIG { return .tooBig }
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

    /// About what the value adds to an encoded result. Text counts what JSON escaping makes of
    /// it: a control character takes six bytes (`\u0001`), a quote or backslash two.
    var estimatedSize: Int {
        switch self {
        case .null, .integer, .real:
            return 40
        case .text(let value, _):
            return value.utf8.reduce(40) { size, byte in
                size + (byte < 0x20 ? 6 : byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "\\") ? 2 : 1)
            }
        case .blob(let data, _):
            return 40 + (data.count + 2) / 3 * 4
        }
    }
}
