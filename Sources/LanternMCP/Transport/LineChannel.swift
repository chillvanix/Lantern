//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Darwin
import Dispatch
import Foundation
import Synchronization

/// Newline-delimited messages over file descriptors: a Unix socket, or stdin and stdout.
///
/// Reading uses a dispatch read source, so no thread blocks waiting for input. Writing goes
/// through its own serial queue: senders never block, messages leave in the order they were
/// sent, and a peer that is slow to read can't stall reading (two peers each blocked writing
/// to the other would otherwise deadlock). Nothing here touches the main thread.
///
/// The two directions end separately. The peer closing its side ends ``lines`` but not
/// writing: a client that sends one request and closes its stdin still reads the answer.
/// Writing ends at ``close()``, or when a write fails because the peer is gone. The
/// descriptors are closed once both directions have ended.
public final class LineChannel: Sendable {
    /// The longest message accepted: a mock rule with a large body is the biggest legitimate one.
    public static let maximumLineLength = 16 * 1024 * 1024

    /// Incoming lines without their newlines. Finishes when the peer closes (or on a read
    /// error). Writing goes on until ``close()``.
    public let lines: AsyncThrowingStream<Data, any Error>

    private let readSource: any DispatchSourceRead
    private let writer: DispatchQueue
    private let writeDescriptor: Int32
    private let lifetime: Lifetime

    /// - Parameters:
    ///   - readDescriptor: Read from this descriptor.
    ///   - writeDescriptor: Write to this one (the same as `readDescriptor` for a socket).
    ///   - ownsDescriptors: Close them when the channel closes (not for stdin and stdout).
    ///   - label: Names the channel's queues, for debugging.
    public init(readDescriptor: Int32, writeDescriptor: Int32, ownsDescriptors: Bool, label: String) {
        let reader = DispatchQueue(label: "dev.lantern.mcp.\(label).read")
        let writer = DispatchQueue(label: "dev.lantern.mcp.\(label).write")
        let source = DispatchSource.makeReadSource(fileDescriptor: readDescriptor, queue: reader)
        let (lines, continuation) = AsyncThrowingStream.makeStream(of: Data.self, throwing: (any Error).self)
        self.lines = lines
        self.readSource = source
        self.writer = writer
        self.writeDescriptor = writeDescriptor
        let lifetime = Lifetime(readDescriptor: readDescriptor, writeDescriptor: writeDescriptor, ownsDescriptors: ownsDescriptors)
        self.lifetime = lifetime

        // Confined to `reader`: only the source's event handler, which runs there, touches them.
        nonisolated(unsafe) var framer = LineFramer(maximumLength: Self.maximumLineLength)
        nonisolated(unsafe) var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        source.setEventHandler {
            // `data` is how many bytes can be read without blocking; 0 means end of file.
            let available = max(Int(source.data), 1)
            let count = read(readDescriptor, &buffer, min(available, buffer.count))
            if count > 0 {
                do {
                    for line in try framer.append(Data(buffer[0..<count])) {
                        continuation.yield(line)
                    }
                } catch {
                    continuation.finish(throwing: error)
                }
            } else if count == 0 {
                if let last = framer.finish() { continuation.yield(last) }
                continuation.finish()
            } else if errno != EAGAIN && errno != EINTR {
                continuation.finish(throwing: POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
            }
        }
        // Cancelling the source is the only safe point to stop reading the descriptor; it
        // happens when the stream ends (end of file, an error, or the reader stopping early).
        source.setCancelHandler {
            continuation.finish()
            writer.async { lifetime.end(\.reading) }
        }
        continuation.onTermination = { _ in source.cancel() }
        source.resume()
    }

    /// Queues one message; the newline is added here. Dropped once writing has ended.
    public func send(_ line: Data) {
        writer.async { [lifetime, readSource, writeDescriptor] in
            guard !lifetime.hasEnded(\.writing) else { return }
            var message = line
            message.append(UInt8(ascii: "\n"))
            // The peer is gone (EPIPE and friends): stop writing, and reading too.
            if !Self.writeAll(message, to: writeDescriptor) {
                lifetime.end(\.writing)
                readSource.cancel()
            }
        }
    }

    /// Returns once every message queued before this call has been written (or dropped,
    /// if writing ended). A process about to exit awaits this so its last answers get out.
    public func flush() async {
        await withCheckedContinuation { continuation in
            writer.async { continuation.resume() }
        }
    }

    /// Closes the channel once the messages already queued are written.
    public func close() {
        writer.async { [lifetime, readSource] in
            lifetime.end(\.writing)
            readSource.cancel()
        }
    }

    /// Writes all of `data`, waiting for room when the descriptor is non-blocking and full.
    /// `false` means the peer is gone.
    private static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return true }
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, base + offset, buffer.count - offset)
                if written >= 0 {
                    offset += written
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    // stdout may be non-blocking (a parent that set O_NONBLOCK on a shared pipe):
                    // a full pipe means a slow reader, not a gone one.
                    guard waitUntilWritable(descriptor) else { return false }
                } else if errno != EINTR {
                    return false
                }
            }
            return true
        }
    }

    /// Blocks the writer queue until `descriptor` can take more bytes. `false` on a poll error;
    /// a closed peer shows as writable, and the next write then reports it.
    private static func waitUntilWritable(_ descriptor: Int32) -> Bool {
        var request = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        while poll(&request, 1, -1) < 0 {
            if errno != EINTR { return false }
        }
        return true
    }
}

extension LineChannel {
    /// Which directions have ended, and the descriptors to close once both have. Changed only
    /// on the channel's writer queue, so the descriptors close after the writes already
    /// queued, never during one. A class of its own so the dispatch handlers needn't retain
    /// the channel.
    private final class Lifetime: Sendable {
        struct Directions {
            var reading = false
            var writing = false
        }

        private let ended = Mutex(Directions())
        private let readDescriptor: Int32
        private let writeDescriptor: Int32
        private let ownsDescriptors: Bool

        init(readDescriptor: Int32, writeDescriptor: Int32, ownsDescriptors: Bool) {
            self.readDescriptor = readDescriptor
            self.writeDescriptor = writeDescriptor
            self.ownsDescriptors = ownsDescriptors
        }

        func hasEnded(_ direction: KeyPath<Directions, Bool>) -> Bool {
            ended.withLock { $0[keyPath: direction] }
        }

        /// Marks one direction ended, and closes the descriptors when both have.
        func end(_ direction: WritableKeyPath<Directions, Bool>) {
            let bothEnded = ended.withLock { state in
                let wasOpen = !(state.reading && state.writing)
                state[keyPath: direction] = true
                return wasOpen && state.reading && state.writing
            }
            guard bothEnded, ownsDescriptors else { return }
            Darwin.close(readDescriptor)
            if writeDescriptor != readDescriptor { Darwin.close(writeDescriptor) }
        }
    }
}
