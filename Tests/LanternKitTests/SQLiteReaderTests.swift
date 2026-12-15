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
        "PRAGMA user_version = 3",
    ])
    func refusesStatementsThatWrite(_ sql: String) throws {
        #expect(throws: SQLiteReaderError.notReadOnly) { try run(sql) }
        #expect(try run("SELECT count(*) FROM drink").rows == [[.integer(3)]])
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

    @Test func interruptsAStatementThatRunsTooLong() {
        let endless = "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n) SELECT count(*) FROM n"
        #expect(throws: SQLiteReaderError.timedOut) { try run(endless) }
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
