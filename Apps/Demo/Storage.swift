//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import SQLite3
import SwiftData

/// An order, kept with SwiftData: its store is `Library/Application Support/default.store`, a
/// SQLite file with Core Data's tables (`ZORDER`, `Z_PRIMARYKEY`, …) for the Database tab.
@Model
final class Order {
    var drinkName: String
    var size: Int
    var price: Double
    var placedAt: Date
    var note: String?

    init(drinkName: String, size: Int, price: Double, placedAt: Date = .now, note: String? = nil) {
        self.drinkName = drinkName
        self.size = size
        self.price = price
        self.placedAt = placedAt
        self.note = note
    }

    static let menu = [("Flat White", 4.8), ("Oat Latte", 5.2), ("Cold Brew", 4.9), ("Cortado", 4.6), ("Mocha", 5.4)]

    static func random(placedAt date: Date = .now) -> Order {
        let (name, price) = menu.randomElement() ?? menu[0]
        let size = Int.random(in: 1...3)
        return Order(drinkName: name, size: size, price: price + Double(size - 1) * 0.4, placedAt: date,
                     note: Bool.random() ? nil : ["extra hot ☕", "no sugar", "to go"].randomElement())
    }

    /// A few orders on first launch, so the store isn't empty.
    @MainActor
    static func seedIfEmpty(_ context: ModelContext) {
        guard (try? context.fetchCount(FetchDescriptor<Order>())) == 0 else { return }
        for index in 0..<12 {
            context.insert(random(placedAt: .now.addingTimeInterval(Double(-index) * 3_600)))
        }
        try? context.save()
    }
}

/// A plain SQLite file next to the SwiftData store, written with the C API the way many apps
/// (or their libraries) keep a journal: `Documents/loyalty.sqlite`.
enum LoyaltyJournal {
    static let url = URL.documentsDirectory.appending(path: "loyalty.sqlite")

    /// Adds one event; creates the table on first use. Returns how many events there are.
    @discardableResult
    static func record(_ kind: String, customer: String) -> Int {
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK else { return 0 }
        defer { sqlite3_close(handle) }
        sqlite3_exec(handle, """
            PRAGMA journal_mode = WAL;
            CREATE TABLE IF NOT EXISTS loyalty_events (
                id INTEGER PRIMARY KEY AUTOINCREMENT, customer TEXT NOT NULL, kind TEXT NOT NULL, at TEXT DEFAULT CURRENT_TIMESTAMP
            );
            """, nil, nil, nil)
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(handle, "INSERT INTO loyalty_events (customer, kind) VALUES (?, ?)", -1, &statement, nil) == SQLITE_OK {
            // SQLITE_TRANSIENT: SQLite copies the strings before these calls return.
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, customer, -1, transient)
            sqlite3_bind_text(statement, 2, kind, -1, transient)
            sqlite3_step(statement)
        }
        sqlite3_finalize(statement)
        var count: OpaquePointer?
        defer { sqlite3_finalize(count) }
        guard sqlite3_prepare_v2(handle, "SELECT count(*) FROM loyalty_events", -1, &count, nil) == SQLITE_OK,
              sqlite3_step(count) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(count, 0))
    }
}
