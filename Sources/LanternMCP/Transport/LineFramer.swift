//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// Splits a byte stream into newline-delimited messages, MCP's stdio framing.
///
/// A line longer than ``maximumLength`` is a protocol violation rather than something to
/// buffer without end: the peer is either broken or hostile, and either way the connection
/// should close.
struct LineFramer {
    struct LineTooLong: LocalizedError {
        let limit: Int
        var errorDescription: String? { "A message is longer than \(limit) bytes." }
    }

    let maximumLength: Int
    /// Bytes of a line not finished yet.
    private var pending = Data()

    init(maximumLength: Int) {
        self.maximumLength = maximumLength
    }

    /// Appends bytes and returns the complete lines they finish, without their line endings.
    /// Blank lines are skipped.
    ///
    /// Only the new bytes are searched for newlines (what was pending had none), and pending
    /// bytes are compacted once per call, so a long line arriving in many reads costs linear time.
    mutating func append(_ bytes: Data) throws(LineTooLong) -> [Data] {
        let searchStart = pending.count
        pending.append(bytes)
        var lines: [Data] = []
        var lineStart = 0
        var position = searchStart
        while let newline = pending[position...].firstIndex(of: UInt8(ascii: "\n")) {
            var line = pending[lineStart..<newline]
            if line.last == UInt8(ascii: "\r") { line = line.dropLast() }
            if !line.isEmpty { lines.append(Data(line)) }
            lineStart = newline + 1
            position = lineStart
        }
        if lineStart > 0 { pending.removeSubrange(0..<lineStart) }
        guard pending.count <= maximumLength else { throw LineTooLong(limit: maximumLength) }
        return lines
    }

    /// What's left when the stream ends: a last line without a newline, if any.
    mutating func finish() -> Data? {
        defer { pending = Data() }
        let line = pending.last == UInt8(ascii: "\r") ? pending.dropLast() : pending
        return line.isEmpty ? nil : Data(line)
    }
}
