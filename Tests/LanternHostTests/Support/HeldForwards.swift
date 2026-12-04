//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost

/// A ``FakeADB`` whose `adb forward tcp:0` waits until the test lets it through, so a test
/// can run another call while a connection is half made, as a slow adb would let it.
final class HeldForwards: CommandRunner {
    let fake: FakeADB
    private let held: (stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation)
    private let gate: (stream: AsyncStream<Void>, continuation: AsyncStream<Void>.Continuation)

    init(_ fake: FakeADB) {
        self.fake = fake
        held = AsyncStream.makeStream()
        gate = AsyncStream.makeStream()
    }

    var adb: ADB { ADB(executable: FakeADB.executable, runner: self) }

    /// Returns once a forward command is waiting.
    func untilHeld() async {
        for await _ in held.stream { return }
    }

    /// Lets the waiting forward command run.
    func letThrough() {
        gate.continuation.yield()
    }

    func run(_ executable: URL, arguments: [String], timeout: Duration) async throws -> CommandResult {
        if arguments.contains("tcp:0") {
            held.continuation.yield()
            for await _ in gate.stream { break }
        }
        return try await fake.run(executable, arguments: arguments, timeout: timeout)
    }
}
