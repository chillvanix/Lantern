//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternKit

@Suite("Wire framing")
struct WireFrameTests {
    @Test func roundTripsAnEnvelope() throws {
        let envelope = try Envelope(LogsChannel.self, device: .cleared)
        let frame = WireFrame.encode(envelope)

        let length = try WireFrame.payloadLength(header: frame.prefix(WireFrame.headerSize))
        #expect(length == frame.count - WireFrame.headerSize)

        let decoded = try WireFrame.decode(payload: frame.dropFirst(WireFrame.headerSize))
        #expect(decoded == envelope)
        guard case .cleared = try decoded.deviceMessage(of: LogsChannel.self) else {
            Issue.record("Wrong message")
            return
        }
    }

    @Test func rejectsOversizedFrames() {
        let header = Data([0x7F, 0xFF, 0xFF, 0xFF])
        #expect(throws: WireFrame.Error.tooLarge(Int(Int32.max))) {
            try WireFrame.payloadLength(header: header)
        }
    }

    @Test func rejectsEmptyAndTruncatedPayloads() {
        #expect(throws: WireFrame.Error.malformed) { try WireFrame.payloadLength(header: Data([0, 0, 0, 0])) }
        #expect(throws: WireFrame.Error.malformed) { try WireFrame.decode(payload: Data([10, 0x61])) }
    }
}

@Suite("Chunking")
struct ChunkingTests {
    @Test func keepsChunksWithinBudget() {
        let chunks = [5, 5, 5, 20, 1, 1].chunked(budget: 10) { $0 }
        #expect(chunks == [[5, 5], [5], [20], [1, 1]])
    }

    @Test func emptyInputHasNoChunks() {
        #expect([Int]().chunked(budget: 10) { $0 }.isEmpty)
    }
}
