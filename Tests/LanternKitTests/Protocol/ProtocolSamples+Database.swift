//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// The database samples (see ``ProtocolSamples``).
extension ProtocolSamples {
    static let queryID = id("D0000000-0000-4000-8000-000000000001")

    static let database: [ProtocolSample] = [
        .host(DatabaseChannel.self, .list),
        .host(DatabaseChannel.self, .schema(path: "Library/Application Support/default.store")),
        .host(DatabaseChannel.self, .query(DatabaseQuery(
            id: queryID, path: "@group.coffee.brew/Orders.sqlite",
            sql: "SELECT name, price FROM \"order\" WHERE note LIKE '%☕%' -- newest first\nORDER BY placed_at DESC", maxRows: 200
        ))),
        .host(DatabaseChannel.self, .watch(path: "@group.coffee.brew/Orders.sqlite")),
        .host(DatabaseChannel.self, .watch(path: nil), variant: "stop"),
        .device(DatabaseChannel.self, .changed(path: "Library/Application Support/default.store")),
        .device(DatabaseChannel.self, .databases([
            DatabaseFile(path: "@group.coffee.brew/Orders.sqlite", size: 4_096, modified: date(-5_000)),
            DatabaseFile(path: "Library/Application Support/default.store", size: 5_368_709_120, modified: date(-1), walSize: 32_992),
            DatabaseFile(path: "Library/Caches/coffee.brew/Cache.db", size: 0, modified: nil),
        ])),
        .device(DatabaseChannel.self, .databases([]), variant: "empty"),
        .device(DatabaseChannel.self, .schema(DatabaseSchema(path: "Library/Application Support/default.store", tables: [
            DatabaseTable(
                name: "ZORDER", kind: .table,
                columns: [
                    DatabaseColumn(name: "Z_PK", type: "INTEGER", isPrimaryKey: true, isNullable: true),
                    DatabaseColumn(name: "ZDRINKNAME", type: "VARCHAR", isPrimaryKey: false, isNullable: true),
                    DatabaseColumn(name: "ZPRICE", type: "", isPrimaryKey: false, isNullable: false),
                ],
                rowCount: 9_007_199_254_740_993, sql: "CREATE TABLE ZORDER ( Z_PK INTEGER PRIMARY KEY, ZDRINKNAME VARCHAR, ZPRICE NOT NULL )"
            ),
            DatabaseTable(name: "Z_METADATA", kind: .table, columns: [], rowCount: nil, sql: nil),
            DatabaseTable(
                name: "cheap", kind: .view,
                columns: [DatabaseColumn(name: "name", type: "TEXT", isPrimaryKey: false, isNullable: true)],
                rowCount: nil, sql: "CREATE VIEW cheap AS SELECT name FROM drink WHERE price < 4.7"
            ),
        ], isWAL: true))),
        .device(DatabaseChannel.self, .result(QueryResult(
            id: queryID, path: "@group.coffee.brew/Orders.sqlite", columns: ["id", "name", "price", "photo", "note", "Name"],
            rows: [
                [.integer(Int64.max), .text(unicode), .real(4.8), .blob(png), .null, .text("")],
                [.integer(-9_007_199_254_740_993), .text("Cortado"), .real(.nan), .blob(allBytes, totalSize: 5_000_000), .text("ab", totalSize: 70_000), .null],
                [.integer(0), .text("Mocha"), .real(-.infinity), .blob(Data()), .real(5e-324), .real(3)],
            ],
            hasMoreRows: true, duration: 0.0125
        ))),
        .device(DatabaseChannel.self, .failure(
            path: "@group.coffee.brew/Orders.sqlite", requestID: queryID,
            message: "Lantern only reads databases: run SELECT, PRAGMA or EXPLAIN statements, not ones that change data."
        )),
        .device(DatabaseChannel.self, .failure(path: "Library/Encrypted.db", requestID: nil, message: "file is not a database"), variant: "schema"),
    ]
}
