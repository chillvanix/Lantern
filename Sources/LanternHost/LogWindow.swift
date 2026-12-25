//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// The part of a long log the list shows: the newest entries, or, while someone is reading further
/// up, everything from the entry they were at. A list slows down with every row it holds, but
/// dropping the oldest row for each new one would pull the text away from under the reader.
public struct LogWindow: Equatable, Sendable {
    public static let page = 2_000

    private var limit = Self.page
    /// While held: when the first shown entry was logged.
    private var start: Date?

    public init() {}

    /// - Parameter entries: every entry that matches the filters, oldest first.
    public func shown(of entries: [LogEntry]) -> ArraySlice<LogEntry> {
        let newest = max(0, entries.count - limit)
        guard let start, let held = entries.firstIndex(where: { $0.date >= start }) else { return entries[newest...] }
        return entries[min(newest, held)...]
    }

    /// Follows the newest entries again.
    public mutating func follow() {
        self = LogWindow()
    }

    /// Stays where it is while new entries arrive.
    public mutating func hold(_ entries: [LogEntry]) {
        start = shown(of: entries).first?.date
    }

    /// One page more of older entries.
    public mutating func showEarlier(of entries: [LogEntry]) {
        limit = shown(of: entries).count + Self.page
        if start != nil { hold(entries) }
    }
}
