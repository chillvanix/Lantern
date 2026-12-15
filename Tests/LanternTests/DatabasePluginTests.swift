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
    let peer = PeerID()
    let store: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "LanternTests-\(UUID().uuidString)")
        let support = root.appending(path: "Library/Application Support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        store = support.appending(path: "default.store")
        var handle: OpaquePointer?
        guard sqlite3_open(support.appending(path: "default.store").path, &handle) == SQLITE_OK else { throw SQLiteReaderError.cannotOpen("") }
        sqlite3_exec(handle, "CREATE TABLE ZORDER (Z_PK INTEGER PRIMARY KEY, ZNAME TEXT); INSERT INTO ZORDER (ZNAME) VALUES ('Flat White')", nil, nil, nil)
        sqlite3_close(handle)
        plugin = DatabasePlugin(root: root)
    }

    @Test func listsTheDatabasesItFinds() async {
        guard case .databases(let files) = await plugin.handle(.list, from: peer) else {
            Issue.record("Expected databases")
            return
        }
        #expect(files.map(\.path) == ["Library/Application Support/default.store"])
    }

    @Test func describesADatabase() async {
        guard case .schema(let schema) = await plugin.handle(.schema(path: "Library/Application Support/default.store"), from: peer) else {
            Issue.record("Expected a schema")
            return
        }
        #expect(schema.tables.map(\.name) == ["ZORDER"])
        #expect(schema.tables.first?.rowCount == 1)
    }

    @Test func answersAQueryWithItsID() async {
        let query = DatabaseQuery(path: "Library/Application Support/default.store", sql: "SELECT ZNAME FROM ZORDER")
        guard case .result(let result) = await plugin.handle(.query(query), from: peer) else {
            Issue.record("Expected a result")
            return
        }
        #expect(result.id == query.id)
        #expect(result.rows == [[.text("Flat White")]])
    }

    @Test func reportsAFailedQueryWithItsID() async {
        let query = DatabaseQuery(path: "Library/Application Support/default.store", sql: "DELETE FROM ZORDER")
        guard case .failure(let path, let requestID, let message) = await plugin.handle(.query(query), from: peer) else {
            Issue.record("Expected a failure")
            return
        }
        #expect(path == query.path)
        #expect(requestID == query.id)
        #expect(message.contains("only reads"))
    }

    @Test(arguments: ["../outside.sqlite", "Library/../../outside.sqlite", "@group.unknown/a.sqlite"])
    func refusesPathsOutsideTheSandbox(_ path: String) async {
        guard case .failure(_, _, let message) = await plugin.handle(.schema(path: path), from: peer) else {
            Issue.record("Expected a failure")
            return
        }
        #expect(message == SandboxPathError.outsideSandbox.errorDescription)
    }

    // MARK: Watching

    @Test func reportsAWriteToTheWatchedDatabase() async throws {
        #expect(await plugin.handle(.watch(path: "Library/Application Support/default.store"), from: peer) == nil)
        #expect(await plugin.changedDatabases().isEmpty)

        var handle: OpaquePointer?
        #expect(sqlite3_open(store.path, &handle) == SQLITE_OK)
        sqlite3_exec(handle, "INSERT INTO ZORDER (ZNAME) VALUES ('Mocha')", nil, nil, nil)
        sqlite3_close(handle)

        let changed = await plugin.changedDatabases()
        #expect(changed.map(\.path) == ["Library/Application Support/default.store"])
        #expect(changed.map(\.peer) == [peer])
        #expect(await plugin.changedDatabases().isEmpty, "reported once")
    }

    @Test func stopsWatchingWhenAskedOrWhenTheHostLeaves() async {
        let path = "Library/Application Support/default.store"
        _ = await plugin.handle(.watch(path: path), from: peer)
        _ = await plugin.handle(.watch(path: nil), from: peer)
        let other = PeerID()
        _ = await plugin.handle(.watch(path: path), from: other)
        await plugin.peerDidDisconnect(other, isLast: true)

        var handle: OpaquePointer?
        #expect(sqlite3_open(store.path, &handle) == SQLITE_OK)
        sqlite3_exec(handle, "INSERT INTO ZORDER (ZNAME) VALUES ('Mocha')", nil, nil, nil)
        sqlite3_close(handle)
        #expect(await plugin.changedDatabases().isEmpty)
    }

    @Test func refusesToWatchOutsideTheSandbox() async {
        guard case .failure(let path, nil, _)? = await plugin.handle(.watch(path: "../x.sqlite"), from: peer) else {
            Issue.record("Expected a failure")
            return
        }
        #expect(path == "../x.sqlite")
    }
}
