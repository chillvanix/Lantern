//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Darwin
import Foundation
import Testing
@testable import LanternMCP

/// The byte-level transport: claiming the socket path.
@Suite("MCP transport", .timeLimit(.minutes(1)))
struct TransportTests {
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
