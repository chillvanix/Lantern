//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import SwiftUI

/// Pretty-prints and colours JSON while keeping the original key order
/// (`JSONSerialization` would scramble it).
enum JSONHighlighter {
    /// Beyond this, colouring costs more than it's worth; fall back to plain text.
    static let highlightLimit = 512 * 1024

    struct Theme {
        var key = Color.purple
        var string = Color(nsColor: .systemRed)
        var number = Color.blue
        var keyword = Color.pink
        var punctuation = Color.secondary
    }

    static func isJSON(_ data: Data) -> Bool {
        guard let first = data.first(where: { !$0.isJSONWhitespace }), first == UInt8(ascii: "{") || first == UInt8(ascii: "[") else {
            return false
        }
        return (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil
    }

    static func highlight(_ data: Data, theme: Theme = Theme()) -> AttributedString {
        guard data.count <= highlightLimit else {
            return AttributedString(String(decoding: data, as: UTF8.self))
        }
        var printer = Printer(bytes: [UInt8](data), theme: theme)
        return printer.run()
    }

    private struct Printer {
        let bytes: [UInt8]
        let theme: Theme
        var output = AttributedString()
        var stack: [UInt8] = []
        var expectingKey = false
        var position = 0

        mutating func run() -> AttributedString {
            while position < bytes.count {
                let byte = bytes[position]
                switch byte {
                case _ where byte.isJSONWhitespace:
                    position += 1
                case UInt8(ascii: "{"), UInt8(ascii: "["):
                    open(byte)
                case UInt8(ascii: "}"), UInt8(ascii: "]"):
                    _ = stack.popLast()
                    newline()
                    emit(String(UnicodeScalar(byte)), theme.punctuation)
                    position += 1
                case UInt8(ascii: ","):
                    emit(",", theme.punctuation)
                    newline()
                    expectingKey = stack.last == UInt8(ascii: "{")
                    position += 1
                case UInt8(ascii: ":"):
                    emit(": ", theme.punctuation)
                    expectingKey = false
                    position += 1
                case UInt8(ascii: "\""):
                    string()
                default:
                    literal()
                }
            }
            return output
        }

        private mutating func open(_ byte: UInt8) {
            let close = byte == UInt8(ascii: "{") ? UInt8(ascii: "}") : UInt8(ascii: "]")
            var next = position + 1
            while next < bytes.count, bytes[next].isJSONWhitespace { next += 1 }
            if next < bytes.count, bytes[next] == close {
                emit(byte == UInt8(ascii: "{") ? "{}" : "[]", theme.punctuation)
                position = next + 1
                return
            }
            emit(String(UnicodeScalar(byte)), theme.punctuation)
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
            emit(String(decoding: bytes[position...end], as: UTF8.self), expectingKey ? theme.key : theme.string)
            position = end + 1
        }

        private mutating func literal() {
            var end = position
            while end < bytes.count, !bytes[end].isJSONDelimiter { end += 1 }
            let token = String(decoding: bytes[position..<end], as: UTF8.self)
            let isKeyword = token == "true" || token == "false" || token == "null"
            emit(token, isKeyword ? theme.keyword : theme.number)
            position = max(end, position + 1)
        }

        private mutating func newline() {
            output += AttributedString("\n" + String(repeating: "  ", count: stack.count))
        }

        private mutating func emit(_ text: String, _ color: Color) {
            var run = AttributedString(text)
            run.foregroundColor = color
            output += run
        }
    }
}

private extension UInt8 {
    var isJSONWhitespace: Bool { self == 0x20 || self == 0x0A || self == 0x0D || self == 0x09 }
    var isJSONDelimiter: Bool {
        isJSONWhitespace || self == UInt8(ascii: ",") || self == UInt8(ascii: "}") || self == UInt8(ascii: "]") || self == UInt8(ascii: ":")
    }
}
