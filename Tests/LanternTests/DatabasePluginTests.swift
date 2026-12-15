//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import SQLite3
import Testing
@testable import Lantern
@testable import LanternKit

@Suite("Database plugin")
struct DatabasePluginTests {
    let root: URL
    let plugin: DatabasePlugin

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "LanternTests-\(UUID().uuidString)")
        let support = root.appending(path: "Library/Application Support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        var handle: OpaquePointer?
        guard sqlite3_open(support.appending(path: "default.store").path, &handle) == SQLITE_OK else { throw SQLiteReaderError.cannotOpen("") }
        sqlite3_exec(handle, "CREATE TABLE ZORDER (Z_PK INTEGER PRIMARY KEY, ZNAME TEXT); INSERT INTO ZORDER (ZNAME) VALUES ('Flat White')", nil, nil, nil)
        sqlite3_close(handle)
        plugin = DatabasePlugin(root: root)
    }

    @Test func listsTheDatabasesItFinds() async {
        guard case .databases(let files) = await plugin.handle(.list) else {
            Issue.record("Expected databases")
            return
        }
        #expect(files.map(\.path) == ["Library/Application Support/default.store"])
    }

    @Test func describesADatabase() async {
        guard case .schema(let schema) = await plugin.handle(.schema(path: "Library/Application Support/default.store")) else {
            Issue.record("Expected a schema")
            return
        }
        #expect(schema.tables.map(\.name) == ["ZORDER"])
        #expect(schema.tables.first?.rowCount == 1)
    }

    @Test func answersAQueryWithItsID() async {
        let query = DatabaseQuery(path: "Library/Application Support/default.store", sql: "SELECT ZNAME FROM ZORDER")
        guard case .result(let result) = await plugin.handle(.query(query)) else {
            Issue.record("Expected a result")
            return
        }
        #expect(result.id == query.id)
        #expect(result.rows == [[.text("Flat White")]])
    }

    @Test func reportsAFailedQueryWithItsID() async {
        let query = DatabaseQuery(path: "Library/Application Support/default.store", sql: "DELETE FROM ZORDER")
        guard case .failure(let path, let requestID, let message) = await plugin.handle(.query(query)) else {
            Issue.record("Expected a failure")
            return
        }
        #expect(path == query.path)
        #expect(requestID == query.id)
        #expect(message.contains("only reads"))
    }

    @Test(arguments: ["../outside.sqlite", "Library/../../outside.sqlite", "@group.unknown/a.sqlite"])
    func refusesPathsOutsideTheSandbox(_ path: String) async {
        guard case .failure(_, _, let message) = await plugin.handle(.schema(path: path)) else {
            Issue.record("Expected a failure")
            return
        }
        #expect(message == SandboxPathError.outsideSandbox.errorDescription)
    }
}
