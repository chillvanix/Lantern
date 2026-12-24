//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// JSON laid out for reading: one member per line, in the order the app sent them
/// (`JSONSerialization` would scramble it) and with every number as written (it would round
/// `12345678901234567890` or `0.10`). Knows what each piece is, so a view can colour it.
public struct JSONText: Sendable {
    public enum Token: Sendable { case key, string, number, keyword, punctuation }

    /// A piece of ``text``; the range counts UTF-16 units, as text views do.
    public struct Run: Sendable {
        public let token: Token
        public let range: NSRange
    }

    public let text: String
    public let runs: [Run]

    /// Lays out JSON that may be cut off at the end (a captured body has a size limit) or be
    /// several values one after another (JSON lines). `nil` when the text isn't JSON, whatever its
    /// label says: laying it out would drop the spaces between its words.
    public init?(_ data: Data) {
        // Through String, so that what the runs count is what the text holds even when the bytes
        // aren't valid UTF-8.
        var printer = Printer(bytes: Array(String(decoding: data.withoutByteOrderMark, as: UTF8.self).utf8))
        guard printer.run() else { return nil }
        text = String(decoding: printer.output, as: UTF8.self)
        runs = printer.runs
    }

    /// Whether the data is a whole JSON object or array.
    public static func isDocument(_ data: Data) -> Bool {
        let data = data.withoutByteOrderMark
        guard let first = data.first(where: { !$0.isJSONWhitespace }), first == UInt8(ascii: "{") || first == UInt8(ascii: "[") else {
            return false
        }
        return (try? JSONSerialization.jsonObject(with: data)) != nil
    }

    /// Lays out a JSON object or array, and leaves any other text as it was.
    public static func formatted(_ text: String) -> String {
        let data = Data(text.utf8)
        guard isDocument(data), let json = JSONText(data) else { return text }
        return json.text
    }
}

private struct Printer {
    let bytes: [UInt8]
    private(set) var output: [UInt8] = []
    private(set) var runs: [JSONText.Run] = []
    /// The length of ``output`` in UTF-16 units.
    private var length = 0
    private var stack: [UInt8] = []
    private var expectingKey = false
    /// Right after a value or a key, where only a comma, a colon or the end can come.
    private var isAfterValue = false
    private var position = 0

    init(bytes: [UInt8]) {
        self.bytes = bytes
        output.reserveCapacity(bytes.count * 3 / 2)
    }

    /// Whether everything read as JSON.
    mutating func run() -> Bool {
        while position < bytes.count {
            let byte = bytes[position]
            switch byte {
            case _ where byte.isJSONWhitespace:
                position += 1
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                guard beginValue() else { return false }
                open(byte)
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                guard stack.popLast() == (byte == UInt8(ascii: "}") ? UInt8(ascii: "{") : UInt8(ascii: "[")) else { return false }
                newline()
                emit([byte], .punctuation)
                isAfterValue = true
                position += 1
            case UInt8(ascii: ","):
                guard !stack.isEmpty, isAfterValue else { return false }
                isAfterValue = false
                emit([byte], .punctuation)
                newline()
                expectingKey = stack.last == UInt8(ascii: "{")
                position += 1
            case UInt8(ascii: ":"):
                guard stack.last == UInt8(ascii: "{"), expectingKey, isAfterValue else { return false }
                isAfterValue = false
                emit([byte, UInt8(ascii: " ")], .punctuation)
                expectingKey = false
                position += 1
            case UInt8(ascii: "\""):
                guard beginValue() else { return false }
                string()
            default:
                guard beginValue(), literal() else { return false }
            }
        }
        return !output.isEmpty
    }

    /// Whether a value may start here. Two in a row inside a container aren't JSON, and closing the
    /// gap between them would show `1 2` as `12`.
    private mutating func beginValue() -> Bool {
        if stack.isEmpty {
            if !output.isEmpty { newline() }
        } else if isAfterValue {
            return false
        }
        isAfterValue = true
        return true
    }

    private mutating func open(_ byte: UInt8) {
        let close = byte == UInt8(ascii: "{") ? UInt8(ascii: "}") : UInt8(ascii: "]")
        var next = position + 1
        while next < bytes.count, bytes[next].isJSONWhitespace { next += 1 }
        if next < bytes.count, bytes[next] == close {
            emit([byte, close], .punctuation)
            position = next + 1
            return
        }
        emit([byte], .punctuation)
        isAfterValue = false
        stack.append(byte)
        expectingKey = byte == UInt8(ascii: "{")
        newline()
        position += 1
    }

    private mutating func string() {
        var end = position + 1
        while end < bytes.count, bytes[end] != UInt8(ascii: "\"") {
            end += bytes[end] == UInt8(ascii: "\\") ? 2 : 1
        }
        end = min(end, bytes.count - 1)
        emit(bytes[position...end], expectingKey ? .key : .string)
        position = end + 1
    }

    /// A number, `true`, `false` or `null`, or the start of one where the text is cut off.
    private mutating func literal() -> Bool {
        var end = position
        while end < bytes.count, !bytes[end].isJSONDelimiter { end += 1 }
        let piece = bytes[position..<end]
        let word = String(decoding: piece, as: UTF8.self)
        let isCutOff = end == bytes.count
        let isKeyword = ["true", "false", "null"].contains { $0 == word || (isCutOff && $0.hasPrefix(word)) }
        guard isKeyword || (Self.startsNumber(piece.first) && piece.allSatisfy(Self.isNumberByte)) else { return false }
        emit(piece, isKeyword ? .keyword : .number)
        position = end
        return true
    }

    private static func startsNumber(_ byte: UInt8?) -> Bool {
        guard let byte else { return false }
        return byte == UInt8(ascii: "-") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte)
    }

    private static func isNumberByte(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "+"), UInt8(ascii: "."), UInt8(ascii: "e"), UInt8(ascii: "E"): true
        default: false
        }
    }

    private mutating func newline() {
        output.append(UInt8(ascii: "\n"))
        output.append(contentsOf: repeatElement(UInt8(ascii: " "), count: stack.count * 2))
        length += 1 + stack.count * 2
    }

    private mutating func emit(_ piece: some Collection<UInt8>, _ token: JSONText.Token) {
        output.append(contentsOf: piece)
        // A UTF-8 sequence is one UTF-16 unit, or two when it's four bytes long.
        let units = piece.reduce(0) { $0 + ($1 & 0xC0 == 0x80 ? 0 : $1 >= 0xF0 ? 2 : 1) }
        runs.append(JSONText.Run(token: token, range: NSRange(location: length, length: units)))
        length += units
    }
}

private extension Data {
    /// Some servers start their JSON with one; it isn't part of the text.
    var withoutByteOrderMark: Data { starts(with: [0xEF, 0xBB, 0xBF]) ? dropFirst(3) : self }
}

private extension UInt8 {
    var isJSONWhitespace: Bool { self == 0x20 || self == 0x0A || self == 0x0D || self == 0x09 }
    var isJSONDelimiter: Bool {
        isJSONWhitespace || self == UInt8(ascii: ",") || self == UInt8(ascii: "}") || self == UInt8(ascii: "]") || self == UInt8(ascii: ":")
            || self == UInt8(ascii: "{") || self == UInt8(ascii: "[") || self == UInt8(ascii: "\"")
    }
}
