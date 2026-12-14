//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Darwin
import Foundation
import Testing
@testable import LanternMCP

/// The byte-level transport: channels over pipes, and claiming the socket path.
@Suite("MCP transport", .timeLimit(.minutes(1)))
struct TransportTests {
    // MARK: - LineChannel

    /// `printf '…ping…' | lantern-mcp`: the client closes its side before reading the answer,
    /// which must still be written.
    @Test func aClientThatClosesItsSideFirstStillGetsTheAnswer() async throws {
        let input = try makePipe()
        let output = try makePipe()
        let request = Data((#"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n").utf8)
        _ = request.withUnsafeBytes { write(input.write, $0.baseAddress, $0.count) }
        Darwin.close(input.write)

        let client = LineChannel(readDescriptor: input.read, writeDescriptor: output.write, ownsDescriptors: true, label: "test")
        await MCPBridge(client: client, socketPath: EndToEndTests.temporarySocketPath(), version: "test").run()
        await client.flush()
        client.close()

        let answer = FileHandle(fileDescriptor: output.read, closeOnDealloc: true).readDataToEndOfFile()
        #expect(String(decoding: answer, as: UTF8.self) == #"{"id":1,"jsonrpc":"2.0","result":{}}"# + "\n")
    }

    /// A non-blocking descriptor that is full means a slow reader, not a gone one.
    @Test func aFullNonBlockingPipeIsWaitedOnNotAbandoned() async throws {
        let input = try makePipe()
        let output = try makePipe()
        defer { [input.read, input.write, output.write].forEach { Darwin.close($0) } }
        _ = fcntl(output.write, F_SETFL, fcntl(output.write, F_GETFL) | O_NONBLOCK)
        let channel = LineChannel(readDescriptor: input.read, writeDescriptor: output.write, ownsDescriptors: false, label: "test")

        // Far more than a pipe's buffer (16 to 64 KB), so writing hits EAGAIN many times.
        let payload = Data(repeating: UInt8(ascii: "a"), count: 1_000_000)
        channel.send(payload)
        channel.send(Data("end".utf8))
        let expected = payload + Data("\nend\n".utf8)
        let reader = Task.detached { () -> Data in
            var received = Data()
            var chunk = [UInt8](repeating: 0, count: 8_192)
            while received.count < expected.count {
                usleep(200) // A slow reader.
                let count = read(output.read, &chunk, chunk.count)
                guard count > 0 else { break }
                received.append(contentsOf: chunk[0..<count])
            }
            return received
        }
        let received = await reader.value
        #expect(received.count == expected.count)
        #expect(received == expected)
        channel.close()
    }

    // MARK: - Claiming the socket path

    @Test func aSecondListenerOnTheSamePathIsInUse() throws {
        let path = EndToEndTests.temporarySocketPath()
        let first = try MCPSocketListener(path: path) { _ in }
        defer { first.stop() }
        #expect(throws: UnixSocket.InUse.self) { try MCPSocketListener(path: path) { _ in } }
        #expect(FileManager.default.fileExists(atPath: path), "the first listener's socket is left alone")
    }

    @Test func aFileThatIsNotASocketIsNeverDeleted() throws {
        let path = EndToEndTests.temporarySocketPath()
        let contents = Data("not a socket".utf8)
        try contents.write(to: URL(filePath: path))
        defer { try? FileManager.default.removeItem(atPath: path) }

        #expect(throws: UnixSocket.NotASocket.self) { try MCPSocketListener(path: path) { _ in } }
        #expect(FileManager.default.contents(atPath: path) == contents)
    }

    @Test func aStaleSocketFromACrashedRunIsReplaced() throws {
        let path = EndToEndTests.temporarySocketPath()
        // Bound and abandoned without unlinking, as a crash leaves it.
        let crashed = try UnixSocket.listen(at: path)
        Darwin.close(crashed.socket)
        Darwin.close(crashed.lock)

        let listener = try MCPSocketListener(path: path) { _ in }
        defer { listener.stop() }
        let probe = try UnixSocket.connect(to: path)
        Darwin.close(probe)
    }
}

/// A raw pipe: bytes written to `write` come out of `read`.
private func makePipe() throws -> (read: Int32, write: Int32) {
    var descriptors: [Int32] = [0, 0]
    guard pipe(&descriptors) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    return (descriptors[0], descriptors[1])
}
