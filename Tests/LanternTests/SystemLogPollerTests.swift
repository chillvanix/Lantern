//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import OSLog
import Testing
@testable import Lantern
@testable import LanternKit

@Suite("System log poller", .timeLimit(.minutes(1)))
struct SystemLogPollerTests {
    /// A burst from several threads used to lose most entries (same or out-of-order timestamps).
    @Test func deliversEveryEntryOfAMultiThreadedBurstExactlyOnce() async throws {
        let subsystem = "tests.burst.\(UUID().uuidString.prefix(6))"
        let buffer = ChangeBuffer<LogEntry>(capacity: 10_000)
        let poller = Task.detached {
            await SystemLogPoller(includesAppleSubsystems: true, interval: .milliseconds(200)).run(into: buffer) { true }
        }

        let logger = Logger(subsystem: subsystem, category: "burst")
        await withTaskGroup(of: Void.self) { group in
            for thread in 0..<4 {
                group.addTask {
                    for index in 0..<250 { logger.notice("burst \(thread, privacy: .public)-\(index, privacy: .public)") }
                }
            }
        }

        var seen = 0
        for _ in 0..<40 where seen < 1_000 {
            try await Task.sleep(for: .milliseconds(250))
            seen = buffer.history().count { $0.subsystem == subsystem }
        }
        poller.cancel()

        let messages = buffer.history().filter { $0.subsystem == subsystem }.map(\.message)
        #expect(messages.count == 1_000)
        #expect(Set(messages).count == 1_000) // no duplicates either
    }
}
