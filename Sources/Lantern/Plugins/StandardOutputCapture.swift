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
/// Each descriptor is redirected into a pipe; a dedicated thread drains it and copies every
/// byte back to the original descriptor, so it still reaches Xcode's console. A ``LineParser``
/// turns complete lines into log entries on another thread, so neither parsing nor a burst of
/// output keeps the pipe full and stalls the app.
enum StandardOutputCapture {
    private struct Stream: Sendable {
        let descriptor: Int32
        let original: Int32
        /// Signalled once the reader has passed everything on to `original`.
        let drained: DispatchSemaphore
    }

    private static let state = OSAllocatedUnfairLock(initialState: [Stream]())

    static func start(into buffer: ChangeBuffer<LogEntry>) {
        _ = exitHandler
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

    /// Output still in a pipe when the process ends is lost, and the last lines before `exit()`
    /// are often the ones that matter. (A crash doesn't come through here: then the reader has
    /// passed on whatever it got to, which is why its thread does nothing else.)
    private static let exitHandler: Void = {
        atexit { StandardOutputCapture.drainAtExit() }
    }()

    private static func drainAtExit() {
        let streams = state.withLock { streams in
            defer { streams.removeAll() }
            return streams
        }
        guard !streams.isEmpty else { return }
        fflush(nil)
        for stream in streams {
            dup2(stream.original, stream.descriptor)
        }
        // A child process may hold the pipe open; don't keep the app from quitting for it.
        let deadline = DispatchTime.now() + .milliseconds(500)
        for stream in streams {
            _ = stream.drained.wait(timeout: deadline)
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

        let drained = DispatchSemaphore(value: 0)
        let parser = LineParser(category: category, buffer: buffer)
        // This thread only reads and passes on, at the highest priority: until it has, the output
        // isn't in Xcode's console, and a crash would lose it.
        let thread = Thread {
            let chunk = UnsafeMutablePointer<UInt8>.allocate(capacity: chunkSize)
            defer {
                chunk.deallocate()
                close(readEnd)
                close(original) // only after the last write to it
                drained.signal()
            }
            while true {
                let count = read(readEnd, chunk, chunkSize)
                // A signal can interrupt the read. Giving up then would close the pipe, and the
                // app's next `print` would end it with SIGPIPE.
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return }
                writeAll(chunk, count: count, to: original)
                parser.append(Data(bytes: chunk, count: count))
            }
        }
        thread.name = "dev.lantern.\(category)"
        thread.qualityOfService = .userInteractive
        thread.start()
        return Stream(descriptor: descriptor, original: original, drained: drained)
    }

    private static let chunkSize = 16 * 1024

    private static func writeAll(_ bytes: UnsafePointer<UInt8>, count: Int, to descriptor: Int32) {
        var written = 0
        while written < count {
            let result = write(descriptor, bytes + written, count - written)
            if result < 0, errno == EINTR { continue }
            guard result > 0 else { return }
            written += result
        }
    }

    /// Under Xcode, `os_log`/`NSLog` messages are also echoed to stderr. Those come in
    /// through `OSLogStore` already (with levels, and without Apple's own noise), so skip
    /// the echo. Two formats:
    /// - classic: "2026-11-28 15:21:00.123 Brew[123:456] …"
    /// - Xcode 15+, the channel its structured console reads:
    ///   "OSLOG-<UUID> 7 80 L 0 {t:…,subsystem:"com.apple.…",…}    …"
    static func isUnifiedLogEcho(_ line: String) -> Bool {
        // Most lines are neither, and the expressions are slow for an app that prints a lot.
        guard let first = line.utf8.first, first == UInt8(ascii: "O") || (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first) else { return false }
        return line.range(of: #"^OSLOG-[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12} "#, options: .regularExpression) != nil
            || line.range(of: #"^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}\.\d+([+-]\d{4})? \S+\[\d+:[0-9a-fx]+\] "#, options: .regularExpression) != nil
    }
}

/// Turns captured output into log entries, one per line, on a queue of its own.
///
/// `@unchecked Sendable`: `pending` is touched only on `queue`.
private final class LineParser: @unchecked Sendable {
    /// Output waiting to be parsed. An app printing faster than that loses lines from Lantern's
    /// console, never from its own output, and never memory.
    private struct Backlog {
        var waiting = 0
        var skipped = 0
    }

    private static let maximumBacklog = 8 * 1024 * 1024
    private static let maximumLineLength = 16 * 1024

    private let category: String
    private let buffer: ChangeBuffer<LogEntry>
    private let queue: DispatchQueue
    private let backlog = OSAllocatedUnfairLock(initialState: Backlog())
    private var pending = Data()

    init(category: String, buffer: ChangeBuffer<LogEntry>) {
        self.category = category
        self.buffer = buffer
        queue = DispatchQueue(label: "dev.lantern.\(category).lines", qos: .utility)
    }

    func append(_ data: Data) {
        let fits = backlog.withLock { backlog in
            guard backlog.waiting + data.count <= Self.maximumBacklog else {
                backlog.skipped += data.count
                return false
            }
            backlog.waiting += data.count
            return true
        }
        guard fits else { return }
        queue.async { [self] in
            parse(data)
            let skipped = backlog.withLock { backlog in
                backlog.waiting -= data.count
                defer { backlog.skipped = 0 }
                return backlog.skipped
            }
            if skipped > 0 { emit("(Lantern skipped \(skipped) bytes of output here: the app prints faster than it can be shown)") }
        }
    }

    private func parse(_ data: Data) {
        pending.append(data)
        var start = pending.startIndex
        while let newline = pending[start...].firstIndex(of: 0x0A) {
            emit(String(decoding: pending[start..<newline], as: UTF8.self))
            start = newline + 1
        }
        pending = Data(pending[start...])
        if pending.count > Self.maximumLineLength { // an endless line: flush it anyway
            emit(String(decoding: pending, as: UTF8.self))
            pending.removeAll(keepingCapacity: true)
        }
    }

    private func emit(_ line: String) {
        let text = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !StandardOutputCapture.isUnifiedLogEcho(text) else { return }
        buffer.append(LogEntry(
            level: .info,
            subsystem: Bundle.main.bundleIdentifier ?? "app",
            category: category,
            message: text,
            origin: .standardOutput
        ))
    }
}
