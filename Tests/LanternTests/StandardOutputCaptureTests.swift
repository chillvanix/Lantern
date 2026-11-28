//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import Lantern
@testable import LanternKit

@Suite("stdout capture", .serialized)
struct StandardOutputCaptureTests {
    @Test func printLandsInTheConsoleAndStillReachesStdout() async throws {
        let buffer = ChangeBuffer<LogEntry>(capacity: 100)
        StandardOutputCapture.start(into: buffer)
        let marker = "lantern-print-\(UUID().uuidString.prefix(6))"
        print("first line")
        print(marker)
        try await Task.sleep(for: .milliseconds(300))
        StandardOutputCapture.stop()

        let lines = buffer.history().filter { $0.origin == .standardOutput }.map(\.message)
        #expect(lines.contains(marker))
        #expect(lines.contains("first line"))
        #expect(buffer.history().first { $0.message == marker }?.category == "print")
    }

    /// stop() hands the original descriptors back; a second start() captures again.
    @Test func captureSurvivesStopAndRestart() async throws {
        let first = ChangeBuffer<LogEntry>(capacity: 100)
        StandardOutputCapture.start(into: first)
        StandardOutputCapture.stop()
        try await Task.sleep(for: .milliseconds(100))

        let second = ChangeBuffer<LogEntry>(capacity: 100)
        StandardOutputCapture.start(into: second)
        let marker = "lantern-again-\(UUID().uuidString.prefix(6))"
        print(marker)
        try await Task.sleep(for: .milliseconds(300))
        StandardOutputCapture.stop()
        #expect(second.history().contains { $0.message == marker })
    }

    @Test(arguments: [
        ("2026-11-28 15:21:00.123 Brew[1234:5678] hello", true),
        ("2026-11-28 15:21:00.123456+0200 Brew[1234:0x1a2b] [Menu] loaded", true),
        // Xcode 15+ structured-console channel, as seen from a device:
        (#"OSLOG-EEA759EF-8C12-45DC-9447-B97A110453AB 7 80 L 0 {t:1795893089.543187,subsystem:"com.apple.coreanimation"}    cannot add handler"#, true),
        ("OSLOG-EEA759EF-8C12-45DC-9447-B97A110453AB 7 80 L 1a {t:1795893118.212682}    cannot add handler to 0 from 0 - dropping", true),
        ("OSLOG-not-a-uuid hello", false),
        ("Order placed: 2 items", false),
        ("2026-11-28 is a Saturday", false),
    ])
    func recognisesUnifiedLogEchoes(line: String, isEcho: Bool) {
        #expect(StandardOutputCapture.isUnifiedLogEcho(line) == isEcho)
    }
}
