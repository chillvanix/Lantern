//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// The adb commands a host needs to find and reach Android apps (docs/protocol.md §2.3),
/// and to start Lantern's agent in them (docs/android-no-sdk.md).
public struct ADB: Sendable {
    public enum Failure: LocalizedError, Equatable, CustomStringConvertible {
        /// adb ran and exited with an error, e.g. `device 'emulator-5554' not found`.
        case failed(command: String, status: Int32, message: String)
        /// adb printed something other than what the command promises.
        case unexpectedOutput(command: String, output: String)

        public var description: String {
            switch self {
            case .failed(let command, let status, let message): "adb \(command) failed (\(status)): \(message)"
            case .unexpectedOutput(let command, let output): "adb \(command) printed \"\(output)\""
            }
        }

        public var errorDescription: String? { description }
    }

    public let executable: URL
    private let runner: any CommandRunner
    /// Ample for a working adb; a hung one (a device that dropped mid-command) is ended.
    private let timeout: Duration

    public init(executable: URL, runner: any CommandRunner = ProcessCommandRunner(), timeout: Duration = .seconds(10)) {
        self.executable = executable
        self.runner = runner
        self.timeout = timeout
    }

    /// Every device and emulator adb knows about, in whatever state.
    public func devices() async throws -> [ADBDevice] {
        ADBDevice.parseList(try await run("devices", "-l"))
    }

    /// The Lantern apps listening on a device right now.
    public func lanternSockets(on serial: String) async throws -> [AndroidAppSocket] {
        AndroidAppSocket.parseTable(try await run("-s", serial, "shell", "cat", "/proc/net/unix"))
    }

    /// Forwards a free TCP port on this Mac to an app's socket; returns the port adb chose.
    public func forward(to socketName: String, on serial: String) async throws -> UInt16 {
        let printed = try await run("-s", serial, "forward", "tcp:0", "localabstract:\(socketName)")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let port = UInt16(printed), port > 0 else {
            throw Failure.unexpectedOutput(command: "forward", output: printed)
        }
        return port
    }

    /// Removes a forward. A forward outlives the app it leads to, so a host always cleans up.
    public func removeForward(localPort: UInt16, on serial: String) async throws {
        _ = try await run("-s", serial, "forward", "--remove", "tcp:\(localPort)")
    }

    /// Every forward adb holds, for every device and every program that made one.
    public func forwards() async throws -> [ADBForward] {
        ADBForward.parseList(try await run("forward", "--list"))
    }

    /// Runs `command` in the device's shell and returns what it printed. adb hands the
    /// device one string, which its shell parses: quote what must stay one word.
    ///
    /// - Parameter timeout: For commands that take longer than adb's usual few seconds,
    ///   such as starting an app and waiting for it.
    public func shell(_ command: String, on serial: String, timeout: Duration? = nil) async throws -> String {
        try await run(["-s", serial, "shell", command], timeout: timeout)
    }

    /// Copies a file from this Mac to the device.
    public func push(_ file: URL, to remotePath: String, on serial: String) async throws {
        // A few megabytes over USB; generous, so a slow cable isn't taken for a hang.
        _ = try await run(["-s", serial, "push", file.path, remotePath], timeout: .seconds(120))
    }

    private func run(_ arguments: String...) async throws -> String {
        try await run(arguments, timeout: nil)
    }

    private func run(_ arguments: [String], timeout: Duration?) async throws -> String {
        let result = try await runner.run(executable, arguments: arguments, timeout: timeout ?? self.timeout)
        guard result.status == 0 else {
            let message = [result.error, result.output]
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
            throw Failure.failed(command: arguments.joined(separator: " "), status: result.status, message: message)
        }
        return result.output
    }
}

/// Finds adb on this Mac.
///
/// An app opened from the Finder doesn't get the shell's environment, so `ANDROID_HOME`
/// and the user's `PATH` are usually missing. The locator therefore also looks where
/// Android Studio and Homebrew put adb, and the user can name it in Settings.
public struct ADBLocator: Sendable {
    /// The path the user chose in Settings; tried first.
    public var customPath: String?
    public var environment: [String: String]
    public var homeDirectory: URL
    public var isExecutable: @Sendable (String) -> Bool

    public init(
        customPath: String? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        isExecutable: @escaping @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    ) {
        self.customPath = customPath
        self.environment = environment
        self.homeDirectory = homeDirectory
        self.isExecutable = isExecutable
    }

    /// Where adb is looked for, in order.
    public var candidates: [String] {
        let sdkRoots = ["ANDROID_HOME", "ANDROID_SDK_ROOT"].compactMap { environment[$0] }
            + [homeDirectory.appending(path: "Library/Android/sdk").path]
        let pathDirectories = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
        let candidates = [customPath].compactMap { $0?.isEmpty == false ? $0 : nil }
            + sdkRoots.map { "\($0)/platform-tools/adb" }
            + (pathDirectories + ["/opt/homebrew/bin", "/usr/local/bin"]).map { "\($0)/adb" }
        var seen: Set<String> = []
        return candidates.filter { seen.insert($0).inserted }
    }

    /// The first candidate that is an executable file, or `nil` when adb isn't installed.
    public func locate() -> URL? {
        candidates.first(where: isExecutable).map { URL(filePath: $0) }
    }
}
