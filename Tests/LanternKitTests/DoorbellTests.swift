//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import os
import Testing
@testable import LanternKit

/// Serialized: both tests use the same port.
@Suite("Doorbell", .serialized, .timeLimit(.minutes(1)))
struct DoorbellTests {
    /// A free port well away from Lantern's, so a Lantern running on this Mac isn't in the way.
    private static let testPort: UInt16 = 47_291

    @Test func aRingIsHeardAtOnce() async throws {
        let rings = OSAllocatedUnfairLock(initialState: 0)
        let doorbell = try Doorbell(port: Self.testPort) { rings.withLock { $0 += 1 } }
        doorbell.start()
        defer { doorbell.stop() }
        try await Task.sleep(for: .milliseconds(50)) // the listener binds

        let started = ContinuousClock.now
        Doorbell.ring(port: Self.testPort)
        while rings.withLock({ $0 }) == 0, ContinuousClock.now - started < .seconds(2) {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(rings.withLock { $0 } == 1)
        // Loose: a CI runner can be slow. What matters is that it doesn't wait for a scan.
        #expect(ContinuousClock.now - started < .seconds(1))
    }

    @Test func ringingWithNobodyListeningReturnsAtOnce() {
        let started = ContinuousClock.now
        Doorbell.ring(port: Self.testPort)
        #expect(ContinuousClock.now - started < .seconds(1))
    }
}
