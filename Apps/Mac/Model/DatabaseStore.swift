//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Observation

/// What the Database tab shows: the app's databases, the chosen one's tables, and the result
/// of the last statement. Reads go through the session's ``DatabaseSource`` (the Simulator
/// container or the app), which the store asks for each time, so it follows the app as it
/// connects and disconnects.
///
/// The chosen database is watched while the tab is open: when the app writes to it, the row
/// counts are read again and a quick statement runs again by itself. A slow one isn't run
/// over and over; ``hasNewData`` says the result is out of date instead.
@MainActor @Observable
final class DatabaseStore {
    private(set) var files: [DatabaseFile] = []
    private(set) var hasLoaded = false
    private(set) var isLoading = false
    private(set) var origin: DatabaseOrigin?
    /// Why the list couldn't be read.
    private(set) var listError: String?

    private(set) var selectedPath: String?
    private(set) var schema: DatabaseSchema?
    private(set) var schemaError: String?

    var sql = ""
    private(set) var result: QueryResult?
    private(set) var queryError: String?
    private(set) var isRunning = false
    /// The database changed after the result was read, and the statement wasn't run again.
    private(set) var hasNewData = false

    /// A statement that finished within this runs again by itself when the database changes.
    static let liveRerunLimit: TimeInterval = 0.5

    /// Set by the session: where to read from right now.
    @ObservationIgnored var source: () async -> Result<any DatabaseSource, any Error> = { .failure(CancellationError()) }
    @ObservationIgnored private var runningQuery: Task<Void, Never>?
    /// The statement behind ``result``, to run again (the editor may hold another by then).
    @ObservationIgnored private var lastQuery: DatabaseQuery?

    var selectedFile: DatabaseFile? { files.first { $0.path == selectedPath } }

    /// Reads the list of databases and keeps the selection if it's still there.
    func reload() async {
        isLoading = true
        defer { isLoading = false }
        do {
            let source = try await source().get()
            origin = source.origin
            files = try await source.databases()
            listError = nil
        } catch {
            listError = error.localizedDescription
        }
        hasLoaded = true
        if let selectedPath, files.contains(where: { $0.path == selectedPath }) {
            await loadSchema(of: selectedPath)
        } else if let first = files.first {
            await select(first.path)
        } else {
            selectedPath = nil
            schema = nil
        }
    }

    func select(_ path: String) async {
        guard path != selectedPath else { return }
        selectedPath = path
        result = nil
        lastQuery = nil
        queryError = nil
        hasNewData = false
        sql = ""
        await loadSchema(of: path)
    }

    /// Reads everything again: the list, the counts, and the last statement (⌘R).
    func refresh() async {
        await reload()
        if let lastQuery, lastQuery.path == selectedPath { run(lastQuery) }
    }

    /// Follows the selected database until the task is cancelled (the tab closed). The
    /// source is asked again when it stops, so watching resumes after a reconnect.
    func watchSelectedDatabase() async {
        while !Task.isCancelled {
            if let path = selectedPath, let source = try? await source().get() {
                for await _ in source.changes(of: path) {
                    guard path == selectedPath else { break } // another database was picked
                    await databaseDidChange(path)
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func databaseDidChange(_ path: String) async {
        await loadSchema(of: path)
        guard let lastQuery, let result, lastQuery.path == path else { return }
        if result.duration <= Self.liveRerunLimit, !isRunning {
            run(lastQuery)
        } else {
            hasNewData = true
        }
    }

    private func loadSchema(of path: String) async {
        do {
            let loaded = try await source().get().schema(of: path)
            guard path == selectedPath else { return }
            schema = loaded
            schemaError = nil
        } catch {
            guard path == selectedPath else { return }
            schema = nil
            schemaError = error.localizedDescription
        }
    }

    /// Shows a table's first rows.
    func browse(_ table: DatabaseTable) {
        sql = DatabaseSources.browseQuery(for: table.name)
        run()
    }

    /// Runs the statement in the editor; a new run replaces one still going.
    func run() {
        guard let path = selectedPath, !sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        run(DatabaseQuery(path: path, sql: sql, maxRows: DatabaseQuery.maximumRows))
    }

    private func run(_ statement: DatabaseQuery) {
        runningQuery?.cancel()
        // A fresh id, so an answer to the run it replaces can't be taken for this one.
        let query = DatabaseQuery(path: statement.path, sql: statement.sql, maxRows: statement.maxRows)
        lastQuery = query
        isRunning = true
        runningQuery = Task {
            do {
                let answer = try await source().get().run(query)
                guard !Task.isCancelled else { return }
                result = answer
                queryError = nil
                hasNewData = false
            } catch {
                guard !Task.isCancelled else { return }
                queryError = error.localizedDescription
            }
            isRunning = false
        }
    }
}
