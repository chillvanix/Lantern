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
/// The chosen database is watched while the tab is open. When the app writes to it, a quick
/// statement runs again by itself and the row counts follow (at most every few seconds: they
/// read whole tables). A slow statement isn't run over and over, and nothing is repeated by
/// itself on a database without a write-ahead log, where every read holds the app's writes
/// back; ``hasNewData`` says the result is out of date instead.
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
    private(set) var result: QueryResult? {
        didSet { rows = (result?.rows ?? []).enumerated().map { ResultRow(id: $0.offset, values: $0.element) } }
    }
    /// The row shown in the inspector. A live update moves it along with its row (``show(_:of:)``).
    var selectedRow: ResultRow.ID?
    /// ``result``'s rows as the table shows them, built once per result rather than on every redraw.
    private(set) var rows: [ResultRow] = []
    private(set) var queryError: String?
    private(set) var isRunning = false
    /// A statement has been running for a moment: time to show a spinner. Most take a
    /// millisecond, and a spinner shown for one frame only makes the bar flicker.
    private(set) var showsProgress = false
    @ObservationIgnored private var progressDelay: Task<Void, Never>?
    /// The database changed after the result was read, and the statement wasn't run again.
    private(set) var hasNewData = false

    /// A statement that finished within this runs again by itself when the database changes.
    static let liveRerunLimit: TimeInterval = 0.5
    /// Row counts are read again at most this often while the app keeps writing.
    static let countsInterval: Duration = .seconds(3)

    /// Set by the session: where to read from right now.
    @ObservationIgnored var source: () async -> Result<any DatabaseSource, any Error> = { .failure(CancellationError()) }
    @ObservationIgnored private var runningQuery: Task<Void, Never>?
    /// The statement behind ``result``, to run again (the editor may hold another by then).
    @ObservationIgnored private var lastQuery: DatabaseQuery?
    /// The statement ``result`` answers: ``lastQuery``, once its answer is in.
    @ObservationIgnored private var shownSQL: String?
    /// The database to open first: the one the app's previous launch was left on.
    @ObservationIgnored private var preferredPath: String?
    /// A pending re-read of the row counts after a change.
    @ObservationIgnored private var countsRefresh: Task<Void, Never>?
    @ObservationIgnored private var countsRead = ContinuousClock.now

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
        } else if let file = files.first(where: { $0.path == preferredPath }) ?? files.first {
            // The editor may hold the previous launch's statement on this database.
            let statement = file.path == preferredPath ? sql : ""
            preferredPath = nil
            await select(file.path, statement: statement)
        } else {
            selectedPath = nil
            schema = nil
        }
    }

    func select(_ path: String, statement: String = "") async {
        guard path != selectedPath else { return }
        // A statement still running on the previous database must not land under this one.
        runningQuery?.cancel()
        setRunning(false)
        countsRefresh?.cancel()
        countsRefresh = nil
        selectedPath = path
        result = nil
        selectedRow = nil
        lastQuery = nil
        queryError = nil
        hasNewData = false
        // Before the wait: the tables can take a while, and by then someone may be typing.
        sql = statement
        await loadSchema(of: path)
    }

    /// Opens the database and statement the app's previous launch was left on. The statement waits
    /// in the editor: the new launch may still be setting the database up.
    func resume(from previous: DatabaseStore) {
        preferredPath = previous.selectedPath ?? previous.preferredPath
        sql = previous.sql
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
                    databaseDidChange(path)
                }
            }
            try? await Task.sleep(for: .seconds(1))
        }
    }

    private func databaseDidChange(_ path: String) {
        scheduleCountsRefresh(of: path)
        guard let lastQuery, let result, lastQuery.path == path else { return }
        if result.duration <= Self.liveRerunLimit, schema?.isWAL != false, !isRunning {
            run(lastQuery)
        } else {
            hasNewData = true
        }
    }

    /// Reads the counts again once a few seconds have passed since the last time, so a burst
    /// of writes costs one count of every table, not one per write.
    private func scheduleCountsRefresh(of path: String) {
        guard countsRefresh == nil, schema?.isWAL != false else { return }
        let wait = max(.zero, countsRead + Self.countsInterval - .now)
        countsRefresh = Task {
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled else { return }
            await loadSchema(of: path)
            // Cancelled meanwhile (another database was picked): the slot may be a newer task's.
            guard !Task.isCancelled else { return }
            countsRefresh = nil
        }
    }

    private func loadSchema(of path: String) async {
        do {
            let loaded = try await source().get().schema(of: path)
            countsRead = .now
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
        setRunning(true)
        runningQuery = Task {
            do {
                let answer = try await source().get().run(query)
                guard !Task.isCancelled, query.path == selectedPath else { return }
                show(answer, of: query)
                queryError = nil
                hasNewData = false
            } catch {
                guard !Task.isCancelled, query.path == selectedPath else { return }
                queryError = error.localizedDescription
            }
            setRunning(false)
        }
    }

    /// Shows an answer, keeping the selected row selected when the same statement ran again.
    private func show(_ answer: QueryResult, of query: DatabaseQuery) {
        var selection: ResultRow.ID?
        if let selectedRow, let result, shownSQL == query.sql {
            let browsed = schema?.tables.first { DatabaseSources.browseQuery(for: $0.name) == query.sql }
            selection = answer.position(ofRow: selectedRow, in: result, keyColumns: browsed?.columns.filter(\.isPrimaryKey).map(\.name) ?? [])
        }
        result = answer
        shownSQL = query.sql
        selectedRow = selection
    }

    private func setRunning(_ running: Bool) {
        isRunning = running
        progressDelay?.cancel()
        guard running else {
            showsProgress = false
            return
        }
        progressDelay = Task {
            try? await Task.sleep(for: .milliseconds(200))
            if !Task.isCancelled, isRunning { showsProgress = true }
        }
    }
}

/// One row of a result; its position is its id.
struct ResultRow: Identifiable {
    let id: Int
    let values: [SQLValue]
}
