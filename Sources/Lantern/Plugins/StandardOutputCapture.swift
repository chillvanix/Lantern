//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Darwin
import Foundation
import LanternKit
import os

/// Mirrors stdout and stderr into the Lantern console: `print()`, swift-log's default
/// handler, Kermit in KMP apps — the logging that never reaches `os_log`.
///
/// Each descriptor is redirected into a pipe; a dedicated thread drains it, copies every
/// byte back to the original descriptor (so Xcode's console is unchanged) and turns
/// complete lines into log entries. The thread never blocks on anything but `read`, so
/// the pipe can't fill up and stall the app.
enum StandardOutputCapture {
    private struct Stream: Sendable {
        let descriptor: Int32
        let original: Int32
        let category: String
    }

    private static let state = OSAllocatedUnfairLock(initialState: [Stream]())

    static func start(into buffer: ChangeBuffer<LogEntry>) {
        state.withLock { streams in
            guard streams.isEmpty else { return }
            // A pipe makes stdio fully buffered; keep `print` line by line.
            setvbuf(stdout, nil, _IOLBF, 0)
            for (descriptor, category) in [(STDOUT_FILENO, "print"), (STDERR_FILENO, "stderr")] {
                if let stream = redirect(descriptor, category: category, into: buffer) {
                    streams.append(stream)
                }
            }
        }
    }

    /// Points stdout/stderr back at their originals. That drops the last reference to each
    /// pipe's write end, so its reader drains what's left, sees EOF, and closes `original`
    /// itself — closing it here could hand its number to a file the app opens next while
    /// the reader is still writing to it.
    static func stop() {
        state.withLock { streams in
            fflush(nil)
            for stream in streams {
                dup2(stream.original, stream.descriptor)
            }
            streams.removeAll()
        }
    }

    private static func redirect(_ descriptor: Int32, category: String, into buffer: ChangeBuffer<LogEntry>) -> Stream? {
        var ends: [Int32] = [0, 0]
        let original = dup(descriptor)
        guard original >= 0, pipe(&ends) == 0 else { return nil }
        let (readEnd, writeEnd) = (ends[0], ends[1])
        guard dup2(writeEnd, descriptor) >= 0 else {
            close(readEnd); close(writeEnd); close(original)
            return nil
        }
        close(writeEnd)

        let thread = Thread {
            var pending = Data()
            let chunk = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
            defer {
                chunk.deallocate()
                close(readEnd)
                close(original) // only after the last write to it
            }
            while true {
                let count = read(readEnd, chunk, 4096)
                guard count > 0 else { return }
                _ = write(original, chunk, count) // keep Xcode's console intact
                pending.append(chunk, count: count)
                while let newline = pending.firstIndex(of: 0x0A) {
                    let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                    pending.removeSubrange(pending.startIndex...newline)
                    emit(line, category: category, into: buffer)
                }
                if pending.count > 16 * 1024 { // an endless line: flush it anyway
                    emit(String(decoding: pending, as: UTF8.self), category: category, into: buffer)
                    pending.removeAll(keepingCapacity: true)
                }
            }
        }
        thread.name = "dev.lantern.\(category)"
        thread.qualityOfService = .utility
        thread.start()
        return Stream(descriptor: descriptor, original: original, category: category)
    }

    private static func emit(_ line: String, category: String, into buffer: ChangeBuffer<LogEntry>) {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isUnifiedLogEcho(text) else { return }
        buffer.append(LogEntry(
            level: .info,
            subsystem: Bundle.main.bundleIdentifier ?? "app",
            category: category,
            message: text,
            origin: .standardOutput
        ))
    }

    /// Under Xcode, `os_log`/`NSLog` messages are also echoed to stderr. Those come in
    /// through `OSLogStore` already (with levels, and without Apple's own noise), so skip
    /// the echo. Two formats:
    /// - classic: "2026-11-28 15:21:00.123 Brew[123:456] …"
    /// - Xcode 15+, the channel its structured console reads:
    ///   "OSLOG-<UUID> 7 80 L 0 {t:…,subsystem:"com.apple.…",…}    …"
    static func isUnifiedLogEcho(_ line: String) -> Bool {
        line.range(of: #"^OSLOG-[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12} "#, options: .regularExpression) != nil
            || line.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d+([+-]\d{4})? \S+\[\d+:[0-9a-fx]+\] "#, options: .regularExpression) != nil
    }
}
