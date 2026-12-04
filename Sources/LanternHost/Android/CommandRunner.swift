//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import os

/// How a finished command exited and what it printed.
public struct CommandResult: Sendable, Equatable {
    public let status: Int32
    public let output: String
    public let error: String

    public init(status: Int32, output: String, error: String = "") {
        self.status = status
        self.output = output
        self.error = error
    }
}

/// Runs an external command. The seam that lets ``ADB`` be tested without adb or a device.
public protocol CommandRunner: Sendable {
    /// - Throws: ``CommandError`` when the command can't start or doesn't finish in time.
    func run(_ executable: URL, arguments: [String], timeout: Duration) async throws -> CommandResult
}

public enum CommandError: Error, Equatable, CustomStringConvertible {
    case couldNotStart(String, reason: String)
    case timedOut(String)

    public var description: String {
        switch self {
        case .couldNotStart(let command, let reason): "\(command) couldn't start: \(reason)"
        case .timedOut(let command): "\(command) didn't finish in time"
        }
    }
}

/// Runs commands as child processes.
///
/// The child's output is read on dispatch threads, not in Swift concurrency's cooperative
/// pool: reading a pipe blocks, and a blocked pool thread is one fewer for every task in
/// the app. Both pipes are drained at the same time so a child that writes a lot to one of
/// them never stalls on the other one filling up.
public struct ProcessCommandRunner: CommandRunner {
    public init() {}

    public func run(_ executable: URL, arguments: [String], timeout: Duration) async throws -> CommandResult {
        let command = ([executable.lastPathComponent] + arguments).joined(separator: " ")
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        do {
            try process.run()
        } catch {
            throw CommandError.couldNotStart(command, reason: error.localizedDescription)
        }

        // Ends a child that hangs (adb waiting on a device that went away mid-command).
        // Whichever comes first, the deadline or the exit, decides how the run ended.
        let outcome = OSAllocatedUnfairLock(initialState: Outcome.running)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout.timeInterval) {
            let isLate = outcome.withLock { state in
                guard state == .running else { return false }
                state = .timedOut
                return true
            }
            if isLate { process.terminate() }
        }

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                let errorData = OSAllocatedUnfairLock(initialState: Data())
                let errorRead = DispatchGroup()
                DispatchQueue.global().async(group: errorRead) {
                    let data = error.fileHandleForReading.readDataToEndOfFile()
                    errorData.withLock { $0 = data }
                }
                let outputData = output.fileHandleForReading.readDataToEndOfFile()
                errorRead.wait()
                process.waitUntilExit()

                let ending = outcome.withLock { state in
                    if state == .running { state = .exited }
                    return state
                }
                guard ending == .exited else { return continuation.resume(throwing: CommandError.timedOut(command)) }
                continuation.resume(returning: CommandResult(
                    status: process.terminationStatus,
                    output: String(decoding: outputData, as: UTF8.self),
                    error: String(decoding: errorData.withLock { $0 }, as: UTF8.self)
                ))
            }
        }
    }

    private enum Outcome {
        case running, exited, timedOut
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
