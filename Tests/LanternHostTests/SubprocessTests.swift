//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import Testing

@Suite("Running a command-line tool")
struct SubprocessTests {
    private func shell(_ script: String, timeout: TimeInterval = 30) async throws -> Subprocess.Output {
        try await Subprocess.run(URL(filePath: "/bin/sh"), arguments: ["-c", script], environment: [:], timeout: timeout)
    }

    @Test func keepsOutputAndErrorsApart() async throws {
        let result = try await shell("echo out; echo oops >&2; exit 3")
        #expect(result.output == "out\n")
        #expect(result.errors == "oops\n")
        #expect(result.status == 3)
    }

    @Test func readsMoreThanAPipeHolds() async throws {
        let result = try await shell("head -c 1000000 /dev/zero | tr '\\0' a; head -c 1000000 /dev/zero | tr '\\0' b >&2")
        #expect(result.output.count == 1_000_000)
        #expect(result.errors.count == 1_000_000)
    }

    /// One that ignores the request to stop, with a child that keeps the pipes open.
    @Test func aHungToolIsGivenUpOn() async {
        let start = ContinuousClock.now
        await #expect(throws: Subprocess.TimedOut.self) { try await shell("trap '' TERM; sleep 20 & sleep 20", timeout: 0.3) }
        #expect(.now - start < .seconds(10))
    }

    /// Waiting with `waitUntilExit()` missed about one exit in ten here, and never returned.
    @Test func everyExitIsNoticed() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<6 {
                group.addTask {
                    for _ in 0..<30 {
                        let result = try await shell("echo hi")
                        #expect(result.output == "hi\n")
                    }
                }
            }
            try await group.waitForAll()
        }
    }

    @Test func aMissingToolIsAnError() async {
        await #expect(throws: (any Error).self) {
            try await Subprocess.run(URL(filePath: "/no/such/tool"), arguments: [], environment: [:], timeout: 5)
        }
    }

    @Test func aCrashIsNotATimeout() async throws {
        #expect(try await shell("kill -SEGV $$").status == SIGSEGV)
    }
}
