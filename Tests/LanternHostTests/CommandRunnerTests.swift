//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternHost

@Suite("Running commands", .timeLimit(.minutes(1)))
struct CommandRunnerTests {
    private let runner = ProcessCommandRunner()
    private let shell = URL(filePath: "/bin/sh")

    @Test func returnsBothStreamsAndTheStatus() async throws {
        let result = try await runner.run(shell, arguments: ["-c", "echo out; echo err >&2; exit 3"], timeout: .seconds(10))
        #expect(result == CommandResult(status: 3, output: "out\n", error: "err\n"))
    }

    /// More than a pipe buffers, on both streams at once: a runner that read one stream to
    /// the end before the other would never return.
    @Test func drainsLargeOutputOnBothStreams() async throws {
        let script = "head -c 300000 /dev/zero | tr '\\0' a; head -c 300000 /dev/zero | tr '\\0' b >&2"
        let result = try await runner.run(shell, arguments: ["-c", script], timeout: .seconds(20))
        #expect(result.output.utf8.count == 300_000)
        #expect(result.error.utf8.count == 300_000)
    }

    /// Many short commands, several at a time, as discovery and a test driving a device run
    /// them. Every one has to come back: waiting for an exit through the run loop
    /// (`Process.waitUntilExit`) could miss an exit that already happened and wait forever.
    @Test(.timeLimit(.minutes(1)))
    func everyShortCommandComesBack() async throws {
        try await withThrowingTaskGroup(of: CommandResult.self) { group in
            for index in 0..<400 {
                group.addTask {
                    try await runner.run(shell, arguments: ["-c", "echo \(index)"], timeout: .seconds(20))
                }
            }
            var finished = 0
            for try await result in group where result.status == 0 {
                finished += 1
            }
            #expect(finished == 400)
        }
    }

    @Test func endsACommandThatHangs() async {
        let start = ContinuousClock.now
        await #expect(throws: CommandError.timedOut("sleep 30")) {
            try await runner.run(URL(filePath: "/bin/sleep"), arguments: ["30"], timeout: .milliseconds(300))
        }
        #expect(ContinuousClock.now - start < .seconds(10))
    }

    @Test func aMissingExecutableCannotStart() async {
        await #expect {
            try await runner.run(URL(filePath: "/nonexistent/adb"), arguments: [], timeout: .seconds(1))
        } throws: { error in
            if case .couldNotStart(let command, _)? = error as? CommandError { command == "adb" } else { false }
        }
    }
}
