//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

// How results are written for a model: every key is always present (`null` when there's no
// value), so the shape of an answer never depends on the data; dates are ISO 8601 in UTC;
// and anything that can be large is cut at a stated size with the cut spelled out.

extension JSONValue {
    init(_ string: String?) { self = string.map(JSONValue.string) ?? .null }
    init(_ number: Int?) { self = number.map(JSONValue.integer) ?? .null }
    init(_ number: Int64?) { self = number.map { .integer(Int(clamping: $0)) } ?? .null }
    init(_ value: Bool?) { self = value.map(JSONValue.bool) ?? .null }
    init(_ id: UUID?) { self = id.map { .string($0.uuidString) } ?? .null }
    init(_ date: Date?) { self = date.map { .string($0.formatted(Output.dateStyle)) } ?? .null }

    /// A finite double, or `null`: JSON has no NaN or infinity.
    init(_ number: Double?) {
        guard let number, number.isFinite else {
            self = .null
            return
        }
        self = .double(number)
    }

    init(_ strings: [String]) { self = .array(strings.map(JSONValue.string)) }
}

enum Output {
    static let dateStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    /// Bytes as text when they are UTF-8 (or a prefix of it), else base64, at most `limit`
    /// bytes of them:
    ///
    ///     { "encoding": "utf8" | "base64", "content": "…", "size": 5120,
    ///       "returned_bytes": 4096, "truncated": true }
    ///
    /// - Parameters:
    ///   - totalSize: The size of the whole thing, when `data` is already only part of it.
    ///   - forceBase64: Return base64 even for text.
    static func bytes(_ data: Data, totalSize: Int? = nil, limit: Int, forceBase64: Bool = false) -> [String: JSONValue] {
        let shown = data.prefix(limit)
        let size = max(totalSize ?? data.count, data.count)
        let text = forceBase64 ? nil : utf8Text(shown, isComplete: shown.count == size)
        return [
            "encoding": text == nil ? "base64" : "utf8",
            "content": .string(text ?? shown.base64EncodedString()),
            "size": .integer(size),
            "returned_bytes": .integer(shown.count),
            "truncated": .bool(shown.count < size),
        ]
    }

    /// Decodes UTF-8 text. A cut prefix may end inside a multi-byte character; up to three
    /// trailing bytes are dropped to find the boundary before deciding the data isn't text.
    private static func utf8Text(_ data: Data, isComplete: Bool) -> String? {
        let tolerance = isComplete ? 0 : min(3, data.count)
        for dropped in 0...tolerance {
            if let text = String(data: data.dropLast(dropped), encoding: .utf8) { return text }
        }
        return nil
    }

    /// A long string cut to `limit` characters, with what was left out said at the end.
    static func text(_ string: String, limit: Int) -> String {
        guard string.count > limit else { return string }
        return "\(string.prefix(limit))… [truncated: \(string.count - limit) more characters]"
    }

    static func headers(_ headers: [HTTPHeader]) -> JSONValue {
        .array(headers.map { ["name": .string($0.name), "value": .string($0.value)] })
    }

    /// The most recent `limit` items of a chronological list, still oldest first, with counts.
    static func tail<Item>(_ items: [Item], limit: Int, key: String, _ transform: (Item) -> JSONValue) -> JSONValue {
        let returned = items.suffix(limit)
        return [
            "total_matches": .integer(items.count),
            "returned": .integer(returned.count),
            key: .array(returned.map(transform)),
        ]
    }
}
