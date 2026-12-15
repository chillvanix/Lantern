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

    /// Set by the session: where to read from right now.
    @ObservationIgnored var source: () async -> Result<any DatabaseSource, any Error> = { .failure(CancellationError()) }
    @ObservationIgnored private var runningQuery: Task<Void, Never>?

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
        queryError = nil
        sql = ""
        await loadSchema(of: path)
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
        runningQuery?.cancel()
        let query = DatabaseQuery(path: path, sql: sql, maxRows: DatabaseQuery.maximumRows)
        isRunning = true
        runningQuery = Task {
            do {
                let answer = try await source().get().run(query)
                guard !Task.isCancelled else { return }
                result = answer
                queryError = nil
            } catch {
                guard !Task.isCancelled else { return }
                queryError = error.localizedDescription
            }
            isRunning = false
        }
    }
}
