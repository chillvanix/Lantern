//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Darwin
import Dispatch
import Foundation

/// Newline-delimited messages over file descriptors: a Unix socket, or stdin and stdout.
///
/// Reading uses a dispatch read source, so no thread blocks waiting for input. Writing goes
/// through its own serial queue: senders never block, messages leave in the order they were
/// sent, and a peer that is slow to read can't stall reading (two peers each blocked writing
/// to the other would otherwise deadlock). Nothing here touches the main thread.
public final class LineChannel: Sendable {
    /// The longest message accepted: a mock rule with a large body is the biggest legitimate one.
    public static let maximumLineLength = 16 * 1024 * 1024

    /// Incoming lines without their newlines. Finishes when the peer closes (or on a read
    /// error); ending the iteration closes the channel.
    public let lines: AsyncThrowingStream<Data, any Error>

    private let readSource: any DispatchSourceRead
    private let writer: DispatchQueue
    private let writeDescriptor: Int32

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
        source.setCancelHandler {
            continuation.finish()
            // After the writes already queued, never during one.
            writer.async {
                guard ownsDescriptors else { return }
                Darwin.close(readDescriptor)
                if writeDescriptor != readDescriptor { Darwin.close(writeDescriptor) }
            }
        }
        continuation.onTermination = { _ in source.cancel() }
        source.resume()
    }

    /// Queues one message; the newline is added here.
    public func send(_ line: Data) {
        let descriptor = writeDescriptor
        let source = readSource
        writer.async {
            guard !source.isCancelled else { return }
            var message = line
            message.append(UInt8(ascii: "\n"))
            // The peer is gone (EPIPE and friends): stop reading too.
            if !Self.writeAll(message, to: descriptor) { source.cancel() }
        }
    }

    /// Closes the channel once the messages already queued are written.
    public func close() {
        let source = readSource
        writer.async { source.cancel() }
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return true }
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, base + offset, buffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    return false
                }
                offset += written
            }
            return true
        }
    }
}
