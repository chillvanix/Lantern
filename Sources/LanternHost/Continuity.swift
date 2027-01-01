//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

extension AppInfo {
    /// Whether this is the app that `previous` was, launched again: the same app on the same
    /// device.
    ///
    /// - Parameter previousHasEnded: The previous one's connection closed. On a Mac two copies of
    ///   an app can run side by side, so only then is the new one its successor; iOS runs one.
    public func isRelaunch(of previous: AppInfo, previousHasEnded: Bool) -> Bool {
        guard sessionID != previous.sessionID, bundleID == previous.bundleID, systemName == previous.systemName else { return false }
        let isSameDevice = if let simulatorUDID, let other = previous.simulatorUDID {
            simulatorUDID == other // Two Simulators can share a name.
        } else {
            deviceName == previous.deviceName
        }
        return isSameDevice && (previousHasEnded || systemName != "macOS")
    }
}

extension QueryResult {
    /// Where the row at `index` of `previous` is in this newer result of the same statement, so
    /// that a selected row stays selected while the app writes. `nil` when it's gone.
    ///
    /// - Parameter keyColumns: The table's primary key, when the statement shows one table: the row
    ///   is then followed through changes to its other values. Otherwise it's found by its values.
    public func position(ofRow index: Int, in previous: QueryResult, keyColumns: [String]) -> Int? {
        guard columns == previous.columns, previous.rows.indices.contains(index) else { return nil }
        let row = previous.rows[index]
        let keys = keyColumns.compactMap { columns.firstIndex(of: $0) }
        let compared = keys.isEmpty || keys.count != keyColumns.count ? Array(columns.indices) : keys
        func isSame(_ other: [SQLValue]) -> Bool {
            compared.allSatisfy { row.indices.contains($0) && other.indices.contains($0) && row[$0] == other[$0] }
        }
        // Where it was first: rows that are equal in every value can't be told apart.
        if rows.indices.contains(index), isSame(rows[index]) { return index }
        return rows.firstIndex(where: isSame)
    }
}

/// A number of seconds in a text field: a point or a comma both start the decimals, whatever the
/// Mac's region says. There, one of them would separate thousands, and `1.5` would become 15.
public struct SecondsFormat: ParseableFormatStyle, ParseStrategy {
    public init() {}

    public var parseStrategy: Self { self }

    public func format(_ value: TimeInterval) -> String {
        let rounded = (value * 100).rounded() / 100
        return rounded == rounded.rounded() && abs(rounded) < 1e15 ? String(Int(rounded)) : String(rounded)
    }

    public func parse(_ text: String) throws -> TimeInterval {
        let text = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = TimeInterval(text), value.isFinite else { throw CocoaError(.formatting) }
        return value
    }
}

extension FormatStyle where Self == SecondsFormat {
    public static var seconds: SecondsFormat { SecondsFormat() }
}
