//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// The app's SQLite databases, read-only. Paths are the files tools' paths. A Simulator app's
/// databases are read from its container on the Mac, so they stay readable after it quits;
/// elsewhere the app's SDK reads them.
enum DatabaseTools {
    static let all = [list, schema, query]

    /// Most characters of one text value in a result; the rest is cut with a note.
    static let textLimit = 1_000
    /// Most bytes of one blob in a result.
    static let blobLimit = 256

    static let list = Tool(
        name: "database_list",
        title: "List databases",
        description: """
            Lists the SQLite databases in the app's sandbox and App Group containers (Core Data, SwiftData, GRDB, \
            plain SQLite), found by their file header whatever their name.
            """,
        inputSchema: Schema.object(["session_id": Schema.sessionID]),
        annotations: .readOnly
    ) { call in
        let files = try await call.session().listDatabases()
        return ["databases": .array(files.map(file))]
    }

    static let schema = Tool(
        name: "database_schema",
        title: "Describe a database",
        description: """
            Tables and views of one database, with their columns and row counts. Core Data and SwiftData name an \
            entity's table Z + its name (ZORDER) and its attributes Z + name (ZDRINKNAME); tables marked \
            internal are the store's own bookkeeping.
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "path": Schema.string("Database path as database_list returns it."),
        ], required: ["path"]),
        annotations: .readOnly
    ) { call in
        let path = try call.arguments.requiredString("path")
        let schema = try await call.session().databaseSchema(path)
        return ["path": .string(schema.path), "tables": .array(schema.tables.map(table))]
    }

    static let query = Tool(
        name: "database_query",
        title: "Query a database",
        description: """
            Runs one read-only SQL statement (SELECT, PRAGMA, EXPLAIN, WITH …) and returns its first rows. \
            Statements that would change data are refused. A statement is stopped after 5 seconds.
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "path": Schema.string("Database path as database_list returns it."),
            "sql": Schema.string("One SQLite statement."),
            "max_rows": Schema.integer("Most rows to return.", minimum: 1, maximum: DatabaseQuery.maximumRows, default: 100),
        ], required: ["path", "sql"]),
        annotations: .readOnly
    ) { call in
        let path = try call.arguments.requiredString("path")
        let sql = try call.arguments.requiredString("sql")
        let maxRows = try call.arguments.integer("max_rows", in: 1...DatabaseQuery.maximumRows) ?? 100
        let result = try await call.session().runDatabaseQuery(DatabaseQuery(path: path, sql: sql, maxRows: maxRows))
        return [
            "path": .string(result.path),
            "columns": .init(result.columns),
            "rows": .array(result.rows.map { .array($0.map(value)) }),
            "returned": .integer(result.rows.count),
            "has_more_rows": .bool(result.hasMoreRows),
            "duration_ms": .double((result.duration * 1_000).rounded()),
        ]
    }

    static func file(_ file: DatabaseFile) -> JSONValue {
        [
            "path": .string(file.path),
            "size": .integer(Int(clamping: file.size)),
            "wal_size": .init(file.walSize),
            "modified": .init(file.modified),
        ]
    }

    static func table(_ table: DatabaseTable) -> JSONValue {
        [
            "name": .string(table.name),
            "kind": .string(table.kind.rawValue),
            "internal": .bool(table.isInternal),
            "row_count": .init(table.rowCount),
            "columns": .array(table.columns.map { column in
                [
                    "name": .string(column.name),
                    "type": .string(column.type),
                    "primary_key": .bool(column.isPrimaryKey),
                    "nullable": .bool(column.isNullable),
                ]
            }),
            "sql": .init(table.sql),
        ]
    }

    /// A value as plain JSON where JSON has the type; a blob is a bytes object, and a real
    /// JSON can't hold (NaN, ±Infinity) is its name as a string.
    static func value(_ value: SQLValue) -> JSONValue {
        switch value {
        case .null:
            return .null
        case .integer(let number):
            return .integer(Int(clamping: number))
        case .real(let number):
            return number.isFinite ? .double(number) : .string(number.isNaN ? "NaN" : number > 0 ? "+Infinity" : "-Infinity")
        case .text(let text, let totalSize):
            let cut = Output.text(text, limit: textLimit)
            guard let totalSize, cut == text else { return .string(cut) }
            // The app already cut it: say so the same way.
            return .string("\(text)… [truncated: \(totalSize - text.utf8.count) more bytes]")
        case .blob(let data, let totalSize):
            return .object(Output.bytes(data, totalSize: totalSize, limit: blobLimit, forceBase64: true))
        }
    }
}
