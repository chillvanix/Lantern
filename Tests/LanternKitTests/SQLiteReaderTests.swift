//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import SQLite3
import Testing

@Suite("SQLite reader")
struct SQLiteReaderTests {
    let folder: URL
    let url: URL

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "LanternSQLite-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        url = folder.appending(path: "orders.sqlite")
        try TestDatabase.write(at: url, """
            CREATE TABLE drink (id INTEGER PRIMARY KEY, name TEXT NOT NULL, price REAL, photo BLOB);
            INSERT INTO drink (name, price, photo) VALUES ('Flat White', 4.8, x'FFD8'), ('Cortado', 4.6, NULL), ('Кава ☕', NULL, NULL);
            CREATE VIEW cheap AS SELECT name FROM drink WHERE price < 4.7;
            """)
    }

    private func run(_ sql: String, maxRows: Int = 200) throws -> QueryResult {
        try SQLiteReader.run(DatabaseQuery(path: "orders.sqlite", sql: sql, maxRows: maxRows), on: url)
    }

    @Test func readsEveryStorageClass() throws {
        let result = try run("SELECT id, name, price, photo FROM drink ORDER BY id")
        #expect(result.columns == ["id", "name", "price", "photo"])
        #expect(result.rows[0] == [.integer(1), .text("Flat White"), .real(4.8), .blob(Data([0xFF, 0xD8]))])
        #expect(result.rows[2] == [.integer(3), .text("Кава ☕"), .null, .null])
        #expect(!result.hasMoreRows)
    }

    @Test func describesTablesAndViews() throws {
        let schema = try SQLiteReader.schema(of: url, path: "orders.sqlite")
        #expect(schema.tables.map(\.name) == ["cheap", "drink"])
        let drink = try #require(schema.tables.first { $0.name == "drink" })
        #expect(drink.kind == .table)
        #expect(drink.rowCount == 3)
        #expect(drink.columns.map(\.name) == ["id", "name", "price", "photo"])
        #expect(drink.columns[0].isPrimaryKey)
        #expect(!drink.columns[1].isNullable)
        #expect(schema.tables.first { $0.name == "cheap" }?.rowCount == nil)
    }

    @Test(arguments: [
        "INSERT INTO drink (name) VALUES ('Mocha')",
        "UPDATE drink SET price = 0",
        "DELETE FROM drink",
        "DROP TABLE drink",
        "CREATE TABLE x (y)",
        "VACUUM INTO '/tmp/copy.sqlite'",
        "BEGIN IMMEDIATE",
        "PRAGMA wal_checkpoint",
    ])
    func refusesStatementsThatWrite(_ sql: String) throws {
        #expect(throws: SQLiteReaderError.notReadOnly) { try run(sql) }
        #expect(try run("SELECT count(*) FROM drink").rows == [[.integer(3)]])
    }

    /// ATTACH would open a file outside the app's containers (any file of the Mac's user, for
    /// a Simulator app read on the Mac).
    @Test func refusesToAttachAnotherDatabase() throws {
        let outside = FileManager.default.temporaryDirectory.appending(path: "outside-\(UUID().uuidString).sqlite")
        try TestDatabase.write(at: outside, "CREATE TABLE secret (x); INSERT INTO secret VALUES ('password')")
        #expect(throws: SQLiteReaderError.notAllowed) { try run("ATTACH DATABASE '\(outside.path)' AS other") }
        #expect(throws: SQLiteReaderError.self) { try run("SELECT * FROM other.secret") }
    }

    /// Some pragmas set process-wide state: in the inspected app, `soft_heap_limit` would shrink
    /// the app's own SQLite caches until it relaunches. Setting any pragma is refused; reading
    /// one, or describing a table, still works.
    @Test(arguments: [
        "PRAGMA soft_heap_limit = 1000", "PRAGMA hard_heap_limit = 1000", "PRAGMA temp_store_directory = '/tmp'",
        "PRAGMA user_version = 3", "PRAGMA cache_size = 1", "PRAGMA main.journal_mode = DELETE",
    ])
    func refusesToSetPragmas(_ sql: String) {
        #expect(throws: SQLiteReaderError.notAllowed) { try run(sql) }
    }

    @Test func readsPragmas() throws {
        #expect(try run("PRAGMA user_version").rows == [[.integer(0)]])
        #expect(try run("PRAGMA table_info(drink)").rows.count == 4)
        #expect(try run("SELECT name FROM pragma_table_info('drink') LIMIT 1").rows == [[.text("id")]])
    }

    /// A statement can build a value of any size; in the inspected app that memory is the app's.
    @Test func refusesToBuildHugeValues() throws {
        #expect(throws: SQLiteReaderError.tooBig) { try run("SELECT zeroblob(\(SQLiteReader.maximumValueLength + 1))") }
        // printf stops at the same limit, but how depends on SQLite's version: newer ones fail
        // the statement, older ones (CI's) give NULL. Either way no such value is ever built.
        do {
            let result = try run("SELECT length(printf('%.*c', 300000000, 'x'))")
            #expect(result.rows == [[.null]])
        } catch {
            #expect(error as? SQLiteReaderError == .tooBig)
        }
    }

    /// The cap is for building values; blobs an app stores are well under it and still read (cut).
    @Test func readsALargeStoredBlob() throws {
        try TestDatabase.write(at: url, "CREATE TABLE photo (data BLOB); INSERT INTO photo VALUES (randomblob(20000000))")
        let result = try run("SELECT data, length(data) FROM photo")
        #expect(result.rows[0][0].isTruncated)
        #expect(result.rows[0][1] == .integer(20_000_000))
    }

    @Test func readsOnItsOwnQueue() async throws {
        let url = url
        let result = try await SQLiteReader.perform {
            try SQLiteReader.run(DatabaseQuery(path: "orders.sqlite", sql: "SELECT count(*) FROM drink"), on: url)
        }
        #expect(result.rows == [[.integer(3)]])
    }

    @Test func refusesMoreThanOneStatement() {
        #expect(throws: SQLiteReaderError.multipleStatements) { try run("SELECT 1; DELETE FROM drink") }
    }

    @Test func allowsATrailingSemicolonAndComment() throws {
        #expect(try run("SELECT 1; -- done").rows == [[.integer(1)]])
    }

    @Test func reportsSQLErrors() {
        #expect(throws: SQLiteReaderError.sqlite("no such table: tea")) { try run("SELECT * FROM tea") }
    }

    @Test func stopsAtTheRowLimit() throws {
        let result = try run("WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n LIMIT 50) SELECT i FROM n", maxRows: 10)
        #expect(result.rows.count == 10)
        #expect(result.hasMoreRows)
    }

    @Test func cutsLongValuesAndKeepsTheirSize() throws {
        let long = String(repeating: "é", count: DatabaseQuery.maximumValueSize) // two bytes each
        let result = try run("SELECT '\(long)', zeroblob(\(DatabaseQuery.maximumValueSize + 1))")
        guard case .text(let text, let textSize) = result.rows[0][0], case .blob(let blob, let blobSize) = result.rows[0][1] else {
            Issue.record("Expected text and a blob")
            return
        }
        #expect(textSize == DatabaseQuery.maximumValueSize * 2)
        #expect(text.utf8.count == DatabaseQuery.maximumValueSize)
        #expect(text.allSatisfy { $0 == "é" })
        #expect(blobSize == DatabaseQuery.maximumValueSize + 1)
        #expect(blob.count == DatabaseQuery.maximumValueSize)
    }

    @Test func interruptsAStatementThatRunsTooLong() throws {
        let endless = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT count(*) FROM n"
        try TestDatabase.write(at: url, "PRAGMA journal_mode = WAL")
        let started = ContinuousClock.now
        #expect(throws: SQLiteReaderError.timedOut(isWAL: true)) { try run(endless) }
        #expect(ContinuousClock.now - started < DatabaseQuery.timeout + .seconds(1))
    }

    /// Without a write-ahead log a reader holds back the app's commits, so reads stop sooner.
    @Test func keepsReadsShortWithoutAWriteAheadLog() {
        let endless = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT count(*) FROM n"
        let started = ContinuousClock.now
        #expect(throws: SQLiteReaderError.timedOut(isWAL: false)) { try run(endless) }
        #expect(ContinuousClock.now - started < DatabaseQuery.timeoutWithoutWAL + .milliseconds(500))
    }

    @Test func saysWhetherADatabaseUsesAWriteAheadLog() throws {
        #expect(try SQLiteReader.schema(of: url, path: "orders.sqlite").isWAL == false)
        try TestDatabase.write(at: url, "PRAGMA journal_mode = WAL")
        #expect(try SQLiteReader.schema(of: url, path: "orders.sqlite").isWAL == true)
    }

    /// A view over a dropped table can't be described; the rest of the schema still is.
    @Test func describesWhatItCanOfABrokenSchema() throws {
        try TestDatabase.write(at: url, "CREATE TABLE gone (x); CREATE VIEW orphan AS SELECT x FROM gone; DROP TABLE gone")
        let schema = try SQLiteReader.schema(of: url, path: "orders.sqlite")
        #expect(schema.tables.map(\.name) == ["cheap", "drink", "orphan"])
        #expect(schema.tables.last?.columns.isEmpty == true)
    }

    /// While the app holds a write lock the reader waits, then fails; it never falls back to
    /// reading the file without locks, which could show a half-written transaction.
    @Test func waitsForTheAppsLockAndNeverReadsAroundIt() throws {
        try TestDatabase.write(at: url, "PRAGMA journal_mode = WAL")
        let app = try TestDatabase.open(url)
        defer { sqlite3_close_v2(app) }
        try TestDatabase.exec(app, "PRAGMA locking_mode = EXCLUSIVE; BEGIN EXCLUSIVE; UPDATE drink SET price = 0")
        #expect(throws: SQLiteReaderError.self) { try run("SELECT price FROM drink") }
        try TestDatabase.exec(app, "ROLLBACK")
    }

    /// The same without WAL, where there's no `-wal` file either: the case that used to fall
    /// back to reading the file as immutable, under the app's open transaction.
    @Test func waitsForTheAppsLockWithoutAWriteAheadLog() throws {
        let app = try TestDatabase.open(url)
        defer { sqlite3_close_v2(app) }
        try TestDatabase.exec(app, "BEGIN EXCLUSIVE; UPDATE drink SET price = 0")
        #expect(throws: SQLiteReaderError.self) { try run("SELECT price FROM drink") }
        try TestDatabase.exec(app, "ROLLBACK")
        #expect(try run("SELECT price FROM drink WHERE id = 1").rows == [[.real(4.8)]])
    }

    /// Read from inside the app: with a read-only connection the app's write failed at once with
    /// "disk I/O error" (`SQLITE_IOERR_LOCK`), whatever its busy timeout.
    @Test func theAppsWriteWaitsForAReadInItsOwnProcess() async throws {
        let app = try TestDatabase.open(url)
        defer { sqlite3_close_v2(app) }
        sqlite3_busy_timeout(app, 5_000)
        let url = url
        let slow = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT count(*) FROM n, drink"
        let read = Task { try await SQLiteReader.perform { try SQLiteReader.run(DatabaseQuery(path: "", sql: slow), on: url, reader: .app) } }
        try await Task.sleep(for: .milliseconds(300))

        try TestDatabase.exec(app, "INSERT INTO drink (name) VALUES ('Mocha')")

        await #expect(throws: SQLiteReaderError.timedOut(isWAL: false)) { try await read.value }
        #expect(try run("SELECT count(*) FROM drink").rows == [[.integer(4)]])
    }

    /// The connection inside the app could write as far as SQLite is concerned; Lantern's own
    /// checks have to refuse it.
    @Test(arguments: [
        "INSERT INTO drink (name) VALUES ('Mocha')", "DELETE FROM drink", "DROP TABLE drink", "VACUUM", "REINDEX", "ANALYZE",
        "BEGIN IMMEDIATE", "PRAGMA incremental_vacuum", "PRAGMA optimize", "PRAGMA journal_mode = WAL", "PRAGMA user_version = 7",
        "PRAGMA query_only = 0",
    ])
    func neverWritesFromInsideTheApp(sql: String) throws {
        let before = try Data(contentsOf: url)
        _ = try? SQLiteReader.run(DatabaseQuery(path: "", sql: sql), on: url, reader: .app)
        #expect(try Data(contentsOf: url) == before)
    }

    /// A journal a crash left behind is the app's to roll back.
    @Test func leavesAHotJournalToTheApp() throws {
        let journal = URL(filePath: url.path + "-journal")
        let content = Data([0xD9, 0xD5, 0x05, 0xF9, 0x20, 0xA1, 0x63, 0xD7]) + Data(count: 504)
        try content.write(to: journal)
        #expect(throws: SQLiteReaderError.writeInProgress) {
            try SQLiteReader.run(DatabaseQuery(path: "", sql: "SELECT 1"), on: url, reader: .app)
        }
        #expect(try Data(contentsOf: journal) == content)

        // `journal_mode = PERSIST` keeps a finished journal, zeroed.
        try Data(count: 512).write(to: journal)
        #expect(try SQLiteReader.run(DatabaseQuery(path: "", sql: "SELECT 1"), on: url, reader: .app).rows == [[.integer(1)]])
    }

    /// SQLite counts a whole table in one step, during which it never asks whether to stop.
    @Test func interruptsCountingALargeTable() throws {
        try TestDatabase.write(at: url, """
            PRAGMA synchronous = 0; CREATE TABLE big (x);
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n LIMIT 400000) INSERT INTO big SELECT zeroblob(3000) FROM n
            """)
        let started = ContinuousClock.now
        _ = try SQLiteReader.schema(of: url, path: "orders.sqlite")
        #expect(ContinuousClock.now - started < SQLiteReader.countingBudgetWithoutWAL + .milliseconds(250))
    }

    /// Values in a wide result are cut shorter, so a row of many long values (escaped six
    /// times over in JSON) can't make one result outgrow a frame.
    @Test func keepsWideResultsSmall() throws {
        let columns = (1...200).map { "printf('%.*c', 65536, char(1)) AS c\($0)" }.joined(separator: ", ")
        let result = try run("SELECT \(columns)")
        let encoded = try WireCoding.encoder.encode(result)
        #expect(encoded.count < DatabaseQuery.maximumResultSize * 2)
        #expect(result.rows.first?.first?.isTruncated == true)
    }

    @Test func refusesAFileThatIsNotADatabase() throws {
        let text = folder.appending(path: "notes.sqlite")
        try Data(String(repeating: "not a database ", count: 100).utf8).write(to: text)
        #expect(!SQLiteReader.hasHeader(text))
        #expect(throws: SQLiteReaderError.self) { try SQLiteReader.schema(of: text, path: "notes.sqlite") }
    }

    /// The app keeps its database open and writes while Lantern reads: the reader sees
    /// committed rows, including those still only in the write-ahead log, and never blocks
    /// the writer.
    @Test func readsAlongsideAWriterInWALMode() throws {
        let writer = try TestDatabase.open(url)
        defer { sqlite3_close_v2(writer) }
        try TestDatabase.exec(writer, "PRAGMA journal_mode = WAL; INSERT INTO drink (name) VALUES ('Mocha')")
        #expect(FileManager.default.fileExists(atPath: url.path + "-wal"))
        #expect(try run("SELECT count(*) FROM drink").rows == [[.integer(4)]])
        try TestDatabase.exec(writer, "INSERT INTO drink (name) VALUES ('Ristretto')")
        #expect(try run("SELECT count(*) FROM drink").rows == [[.integer(5)]])
    }

    /// A WAL database nobody has open has no `-wal` and `-shm` files; a crashed or quit app
    /// leaves it like this, and the Mac reads it from the Simulator's container.
    @Test func readsAWALDatabaseNobodyHasOpen() throws {
        try TestDatabase.write(at: url, "PRAGMA journal_mode = WAL")
        #expect(!FileManager.default.fileExists(atPath: url.path + "-wal"))
        #expect(try run("SELECT count(*) FROM drink").rows == [[.integer(3)]])
    }

    @Test func findsDatabasesByTheirHeader() throws {
        let documents = folder.appending(path: "Documents")
        try FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        try TestDatabase.write(at: documents.appending(path: "cache.db"), "CREATE TABLE t (x)")
        try Data(repeating: 1, count: 100).write(to: documents.appending(path: "image.png"))
        // The header alone doesn't make a database: a file that isn't whole pages is skipped unopened.
        try (Data("SQLite format 3\0".utf8) + Data(count: 600)).write(to: documents.appending(path: "fake.sqlite"))
        let group = FileManager.default.temporaryDirectory.appending(path: "LanternGroup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        try TestDatabase.write(at: group.appending(path: "Shared.store"), "CREATE TABLE t (x)")

        let roots = SandboxRoots(sandbox: folder, groupContainers: ["group.coffee.brew": group])
        let paths = roots.findDatabases().map(\.path)
        #expect(paths == ["@group.coffee.brew/Shared.store", "Documents/cache.db", "orders.sqlite"])
    }
}

/// Creates databases the way an app would, with the C API the reader itself uses.
enum TestDatabase {
    static func open(_ url: URL) throws -> OpaquePointer {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else { throw SQLiteReaderError.cannotOpen(url.path) }
        return handle
    }

    static func exec(_ handle: OpaquePointer, _ sql: String) throws {
        var message: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(handle, sql, nil, nil, &message) == SQLITE_OK else {
            defer { sqlite3_free(message) }
            throw SQLiteReaderError.sqlite(message.map { String(cString: $0) } ?? "")
        }
    }

    static func write(at url: URL, _ sql: String) throws {
        let handle = try open(url)
        defer { sqlite3_close_v2(handle) }
        try exec(handle, sql)
    }
}
