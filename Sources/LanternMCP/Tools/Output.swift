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
    ///   - offset: Where in the whole thing `data` starts.
    ///   - forceBase64: Return base64 even for text.
    static func bytes(_ data: Data, totalSize: Int? = nil, offset: Int = 0, limit: Int, forceBase64: Bool = false) -> [String: JSONValue] {
        let size = max(totalSize ?? 0, offset + data.count)
        let cut = data.prefix(limit)
        let text = forceBase64 ? nil : utf8Prefix(of: cut, isComplete: offset + cut.count == size)
        // `returned_bytes` counts what `content` holds, so a client can resume reading there.
        let returnedBytes = text?.byteCount ?? cut.count
        return [
            "encoding": text == nil ? "base64" : "utf8",
            "content": .string(text?.string ?? cut.base64EncodedString()),
            "size": .integer(size),
            "returned_bytes": .integer(returnedBytes),
            "truncated": .bool(offset + returnedBytes < size),
        ]
    }

    /// The bytes as UTF-8 text, or `nil` when they aren't text. A cut prefix may end inside a
    /// multi-byte character; that partial character is left out (it says nothing a model can
    /// read), and `byteCount` says how many bytes the text holds.
    private static func utf8Prefix(of data: Data, isComplete: Bool) -> (string: String, byteCount: Int)? {
        let text = isComplete ? data : data.dropLast(partialCharacterLength(atEndOf: data))
        return String(data: text, encoding: .utf8).map { ($0, text.count) }
    }

    /// How many bytes at the end of `data` begin a UTF-8 character that the data cuts short:
    /// a lead byte announcing more continuation bytes (`10xxxxxx`) than follow it. Zero when
    /// the data ends on a character boundary, or when the end isn't UTF-8 at all (decoding
    /// then fails on its own).
    private static func partialCharacterLength(atEndOf data: Data) -> Int {
        var continuationBytes = 0
        for byte in data.suffix(4).reversed() {
            if byte & 0b1100_0000 == 0b1000_0000 {
                continuationBytes += 1
                continue
            }
            let characterLength = switch byte {
            case 0xF0...: 4
            case 0xE0...: 3
            case 0xC0...: 2
            default: 1
            }
            return characterLength > continuationBytes + 1 ? continuationBytes + 1 : 0
        }
        return 0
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
