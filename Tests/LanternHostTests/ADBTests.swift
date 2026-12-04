//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternHost

@Suite("adb commands")
struct ADBTests {
    @Test func runsTheDocumentedCommands() async throws {
        let fake = FakeADB()
        fake.attach("emulator-5554", .init(model: "Pixel_9", sockets: ["lantern_coffee.brew_42"]))
        let adb = fake.adb

        #expect(try await adb.devices().map(\.displayName) == ["Pixel 9"])
        #expect(try await adb.lanternSockets(on: "emulator-5554").map(\.pid) == [42])
        let port = try await adb.forward(to: "lantern_coffee.brew_42", on: "emulator-5554")
        #expect(try await adb.forwards().map(\.localPort) == [port])
        try await adb.removeForward(localPort: port, on: "emulator-5554")

        #expect(fake.commands == [
            ["devices", "-l"],
            ["-s", "emulator-5554", "shell", "cat", "/proc/net/unix"],
            ["-s", "emulator-5554", "forward", "tcp:0", "localabstract:lantern_coffee.brew_42"],
            ["forward", "--list"],
            ["-s", "emulator-5554", "forward", "--remove", "tcp:\(port)"],
        ])
    }

    @Test func aFailingCommandThrowsWhatAdbSaid() async {
        let adb = FakeADB().adb
        await #expect(throws: ADB.Failure.failed(
            command: "-s gone forward --remove tcp:1", status: 1, message: "adb: device 'gone' not found"
        )) {
            try await adb.removeForward(localPort: 1, on: "gone")
        }
    }

    @Test func aForwardThatPrintsNoPortIsAnError() async {
        let adb = ADB(executable: FakeADB.executable, runner: Scripted(output: "error: cannot bind listener\n"))
        await #expect(throws: ADB.Failure.unexpectedOutput(command: "forward", output: "error: cannot bind listener")) {
            try await adb.forward(to: "lantern_a_1", on: "emulator-5554")
        }
    }

    /// Prints the same output, successfully, for any command.
    private struct Scripted: CommandRunner {
        let output: String
        func run(_ executable: URL, arguments: [String], timeout: Duration) async throws -> CommandResult {
            CommandResult(status: 0, output: output)
        }
    }
}

@Suite("Finding adb")
struct ADBLocatorTests {
    private let home = URL(filePath: "/Users/dev")

    private func locator(custom: String? = nil, environment: [String: String] = [:], existing: Set<String>) -> ADBLocator {
        ADBLocator(customPath: custom, environment: environment, homeDirectory: home, isExecutable: { existing.contains($0) })
    }

    @Test func prefersTheUsersChoice() {
        let found = locator(custom: "/opt/tools/adb", environment: ["ANDROID_HOME": "/sdk"],
                            existing: ["/opt/tools/adb", "/sdk/platform-tools/adb"]).locate()
        #expect(found?.path == "/opt/tools/adb")
    }

    @Test func thenTheSDKTheEnvironmentNames() {
        let found = locator(environment: ["ANDROID_SDK_ROOT": "/sdk", "PATH": "/usr/bin:/tools"],
                            existing: ["/sdk/platform-tools/adb", "/tools/adb"]).locate()
        #expect(found?.path == "/sdk/platform-tools/adb")
    }

    /// An app opened from the Finder has neither ANDROID_HOME nor the shell's PATH.
    @Test func findsAndroidStudiosSDKWithoutAnEnvironment() {
        let found = locator(existing: ["/Users/dev/Library/Android/sdk/platform-tools/adb", "/opt/homebrew/bin/adb"]).locate()
        #expect(found?.path == "/Users/dev/Library/Android/sdk/platform-tools/adb")
    }

    @Test func thenThePathAndHomebrew() {
        #expect(locator(environment: ["PATH": "/usr/bin:/tools"], existing: ["/tools/adb"]).locate()?.path == "/tools/adb")
        #expect(locator(existing: ["/opt/homebrew/bin/adb"]).locate()?.path == "/opt/homebrew/bin/adb")
    }

    @Test func aChoiceThatIsGoneFallsBackToTheUsualPlaces() {
        let found = locator(custom: "/moved/adb", existing: ["/usr/local/bin/adb"]).locate()
        #expect(found?.path == "/usr/local/bin/adb")
    }

    @Test func nothingInstalledIsNil() {
        #expect(locator(custom: "", environment: ["PATH": "/usr/bin"], existing: []).locate() == nil)
    }

    @Test func eachPlaceIsLookedAtOnce() {
        let candidates = locator(environment: ["ANDROID_HOME": "/sdk", "ANDROID_SDK_ROOT": "/sdk", "PATH": "/opt/homebrew/bin"],
                                 existing: []).candidates
        #expect(Set(candidates).count == candidates.count)
        #expect(candidates.contains("/opt/homebrew/bin/adb"))
    }
}
