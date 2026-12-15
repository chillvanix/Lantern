//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import SQLite3
import Testing

@MainActor
@Suite("Database sources")
struct DatabasesTests {
    static func appInfo(isSimulator: Bool, sandboxPath: String = "/sandbox", plugins: [PluginID] = [.files]) -> AppInfo {
        AppInfo(
            sessionID: UUID(), appName: "Brew", bundleID: "coffee.brew", appVersion: "1", buildNumber: "1", deviceName: "iPhone",
            deviceModel: "iPhone18,1", systemName: "iOS", systemVersion: "26.1", isSimulator: isSimulator, launchDate: .now,
            sandboxPath: sandboxPath, sdkVersion: "0.6.0", protocolVersion: 2, plugins: plugins, icon: nil
        )
    }

    // MARK: Choosing

    @Test func aSimulatorAppIsReadFromItsContainer() throws {
        let info = Self.appInfo(isSimulator: true, plugins: [.database])
        let source = try DatabaseSources.source(for: info, connection: InMemoryApp(), fileExists: { _ in true }).get()
        #expect(source.origin == .container)
    }

    @Test func aDeviceAppIsAskedThroughItsSDK() throws {
        let info = Self.appInfo(isSimulator: false, plugins: [.database])
        let source = try DatabaseSources.source(for: info, connection: InMemoryApp(), fileExists: { _ in true }).get()
        #expect(source.origin == .app)
    }

    @Test func aSimulatorAppWithoutAContainerFallsBackToItsSDK() throws {
        let info = Self.appInfo(isSimulator: true, plugins: [.database])
        let source = try DatabaseSources.source(for: info, connection: InMemoryApp(), fileExists: { _ in false }).get()
        #expect(source.origin == .app)
    }

    @Test func saysWhyThereIsNoSource() {
        let device = DatabaseSources.source(for: Self.appInfo(isSimulator: false), connection: InMemoryApp(), fileExists: { _ in true })
        #expect(throws: DatabaseSources.Unavailable.pluginMissing) { try device.get() }
        let simulator = DatabaseSources.source(for: Self.appInfo(isSimulator: true), connection: InMemoryApp(), fileExists: { _ in false })
        #expect(throws: DatabaseSources.Unavailable.containerMissing) { try simulator.get() }
    }

    @Test func parsesSimctlGroupContainers() {
        let output = """
            group.coffee.brew\t/Users/me/Library/Developer/CoreSimulator/Devices/5A1B/data/Containers/Shared/AppGroup/9E2C
            group.coffee.widgets    /Users/me/Shared Folder/AppGroup/1F00
            garbage
            """
        let groups = DatabaseSources.parseGroupContainers(output)
        #expect(groups["group.coffee.brew"]?.path == "/Users/me/Library/Developer/CoreSimulator/Devices/5A1B/data/Containers/Shared/AppGroup/9E2C")
        #expect(groups["group.coffee.widgets"]?.path == "/Users/me/Shared Folder/AppGroup/1F00")
        #expect(groups.count == 2)
    }

    @Test func browsingATableQuotesItsName() {
        #expect(DatabaseSources.browseQuery(for: #"odd "name""#, limit: 5) == #"SELECT * FROM "odd ""name""" LIMIT 5"#)
    }

    // MARK: Reading

    @Test func readsAContainerOnDisk() async throws {
        let container = FileManager.default.temporaryDirectory.appending(path: "LanternHost-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: container.appending(path: "Documents"), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        #expect(sqlite3_open(container.appending(path: "Documents/brew.sqlite").path, &handle) == SQLITE_OK)
        sqlite3_exec(handle, "CREATE TABLE drink (name TEXT); INSERT INTO drink VALUES ('Mocha')", nil, nil, nil)
        sqlite3_close(handle)

        let source = ContainerDatabases(roots: SandboxRoots(sandbox: container))
        #expect(try await source.databases().map(\.path) == ["Documents/brew.sqlite"])
        #expect(try await source.schema(of: "Documents/brew.sqlite").tables.map(\.name) == ["drink"])
        let result = try await source.run(DatabaseQuery(path: "Documents/brew.sqlite", sql: "SELECT name FROM drink"))
        #expect(result.rows == [[.text("Mocha")]])
        await #expect(throws: SandboxPathError.outsideSandbox) {
            try await source.schema(of: "../elsewhere.sqlite")
        }
    }

    @Test func asksTheAppAndMatchesAnswersByRequest() async throws {
        let app = InMemoryApp()
        app.answerDatabase = { message in
            switch message {
            case .list:
                return .databases([DatabaseFile(path: "a.sqlite", size: 4_096, modified: nil)])
            case .schema(let path):
                return .failure(path: path, requestID: nil, message: "file is not a database")
            case .query(let query):
                return .result(QueryResult(id: query.id, path: query.path, columns: ["x"], rows: [[.integer(1)]], hasMoreRows: false, duration: 0))
            case .watch:
                return .databases([])
            }
        }
        let source = AppDatabases(connection: app)
        #expect(try await source.databases().map(\.path) == ["a.sqlite"])
        await #expect(throws: SessionError.refused("file is not a database")) {
            try await source.schema(of: "a.sqlite")
        }
        let result = try await source.run(DatabaseQuery(path: "a.sqlite", sql: "SELECT 1"))
        #expect(result.rows == [[.integer(1)]])
        #expect(app.windowMessages.isEmpty)
    }

    @Test func aRefusedQueryFailsWithTheAppsReason() async {
        let app = InMemoryApp()
        app.answerDatabase = { message in
            guard case .query(let query) = message else { return .databases([]) }
            return .failure(path: query.path, requestID: query.id, message: "Run one statement at a time.")
        }
        await #expect(throws: SessionError.refused("Run one statement at a time.")) {
            try await AppDatabases(connection: app).run(DatabaseQuery(path: "a.sqlite", sql: "SELECT 1; SELECT 2"))
        }
    }

    // MARK: Copying

    @Test func copiesResultsAsTSVAndJSON() {
        let result = QueryResult(
            id: UUID(), path: "a.sqlite", columns: ["name", "price", "note", "photo"],
            rows: [[.text("Flat\tWhite"), .real(4.5), .null, .blob(Data([0xFF, 0xD8]))], [.text("Mocha"), .real(.nan), .text("x\ny"), .integer(3)]],
            hasMoreRows: false, duration: 0
        )
        #expect(result.tabSeparated() == "name\tprice\tnote\tphoto\nFlat White\t4.5\t\t/9g=\nMocha\tnan\tx y\t3")
        #expect(result.json().contains(#""note" : null"#))
        #expect(result.json().contains(#""price" : "nan""#))
        #expect(result.json().contains(#""photo" : "/9g=""#))
    }

    // MARK: Watching

    @Test func aContainerReportsWritesToTheDatabase() async throws {
        let container = FileManager.default.temporaryDirectory.appending(path: "LanternHost-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        let url = container.appending(path: "brew.sqlite")
        var handle: OpaquePointer?
        #expect(sqlite3_open(url.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        sqlite3_exec(handle, "PRAGMA journal_mode = WAL; CREATE TABLE drink (name TEXT)", nil, nil, nil)

        var changes = ContainerDatabases(roots: SandboxRoots(sandbox: container)).changes(of: "brew.sqlite").makeAsyncIterator()
        try await Task.sleep(for: .milliseconds(100)) // let the watcher take its first look
        sqlite3_exec(handle, "INSERT INTO drink VALUES ('Mocha')", nil, nil, nil)
        #expect(await changes.next() != nil)
    }

    @Test func theAppIsAskedToWatchAndToldToStop() async throws {
        let app = InMemoryApp()
        let source = AppDatabases(connection: app)
        // Watched the way the window watches: in a task, stopped by cancelling it.
        let watcher = Task { @MainActor in
            var count = 0
            for await _ in source.changes(of: "a.sqlite") {
                count += 1
                if count == 2 { break }
            }
            return count
        }
        try await Task.sleep(for: .milliseconds(20))
        try app.send(DatabaseChannel.self, .changed(path: "other.sqlite")) // not the watched one
        try app.send(DatabaseChannel.self, .changed(path: "a.sqlite"))
        try await Task.sleep(for: .milliseconds(20))
        try app.send(DatabaseChannel.self, .changed(path: "a.sqlite"))
        #expect(await watcher.value == 2)
        try await Task.sleep(for: .milliseconds(50))
        #expect(watches(in: app) == ["a.sqlite", nil], "one watch, then told to stop")
        #expect(app.windowMessages.count == 1, "the other database's change isn't taken")
    }

    /// The first change after watching again reaches the new watch (a request-and-answer
    /// watch left a tombstone behind that took it).
    @Test func watchingAgainMissesNoChange() async throws {
        let app = InMemoryApp()
        let source = AppDatabases(connection: app)
        for _ in 0..<2 {
            let watcher = Task { @MainActor in
                for await _ in source.changes(of: "a.sqlite") { return true }
                return false
            }
            try await Task.sleep(for: .milliseconds(20))
            try app.send(DatabaseChannel.self, .changed(path: "a.sqlite"))
            #expect(await watcher.value)
        }
    }

    @Test func watchingEndsWhenTheAppDisconnects() async throws {
        let app = InMemoryApp()
        let watcher = Task { @MainActor in
            for await _ in AppDatabases(connection: app).changes(of: "a.sqlite") {}
            return true
        }
        try await Task.sleep(for: .milliseconds(20))
        app.disconnect()
        #expect(await watcher.value)
    }

    private func watches(in app: InMemoryApp) -> [String?] {
        app.received.compactMap { envelope -> String?? in
            guard case .watch(let path)? = try? envelope.hostMessage(of: DatabaseChannel.self) else { return nil }
            return path
        }
    }
}
