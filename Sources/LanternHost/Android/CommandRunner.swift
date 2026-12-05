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

public enum CommandError: LocalizedError, Equatable, CustomStringConvertible {
    case couldNotStart(String, reason: String)
    case timedOut(String)

    public var description: String {
        switch self {
        case .couldNotStart(let command, let reason): "\(command) couldn't start: \(reason)"
        case .timedOut(let command): "\(command) didn't finish in time"
        }
    }

    public var errorDescription: String? { description }
}

/// Runs commands as child processes.
///
/// Nothing here blocks a thread while the child runs. Its output arrives through the pipes'
/// readability callbacks and its exit through `terminationHandler`; the call resumes once
/// all three have finished. An earlier version read both pipes to the end and then called
/// `Process.waitUntilExit()` on dispatch threads. Under load that hung for good: every
/// command held up to three threads, so many commands at once used up the threads that the
/// remaining reads needed, and `waitUntilExit` (which waits on a run loop) could miss an
/// exit that had already happened. Both pipes are still drained at the same time, so a
/// child that writes a lot to one of them never stalls on the other one filling up.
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

        // Set before the launch, so even a child that exits at once is seen to exit.
        let finished = DispatchGroup()
        finished.enter()
        process.terminationHandler = { _ in finished.leave() }
        do {
            try process.run()
        } catch {
            throw CommandError.couldNotStart(command, reason: error.localizedDescription)
        }
        let outputDrain = PipeDrain(output, group: finished)
        let errorDrain = PipeDrain(error, group: finished)

        return try await withCheckedThrowingContinuation { continuation in
            // Whichever comes first, the exit or the deadline, decides how the run ended,
            // and only that one resumes the caller.
            let outcome = OSAllocatedUnfairLock(initialState: Outcome.running)
            let end: @Sendable (Outcome) -> Bool = { ending in
                outcome.withLock { state in
                    guard state == .running else { return false }
                    state = ending
                    return true
                }
            }

            finished.notify(queue: .global()) {
                guard end(.exited) else { return }
                continuation.resume(returning: CommandResult(
                    status: process.terminationStatus, output: outputDrain.text, error: errorDrain.text
                ))
            }
            // Ends a child that hangs (adb waiting on a device that went away mid-command).
            // The caller is answered at once, even if something the child started keeps
            // its pipes open.
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout.timeInterval) {
                guard end(.timedOut) else { return }
                process.terminate()
                continuation.resume(throwing: CommandError.timedOut(command))
            }
        }
    }

    private enum Outcome {
        case running, exited, timedOut
    }
}

/// Collects everything a pipe delivers without holding a thread: the file handle calls back
/// whenever data is available, and an empty read means the writer closed its end.
private final class PipeDrain: Sendable {
    private struct State {
        var data = Data()
        var isFinished = false
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Enters `group` now and leaves it once the pipe reaches its end.
    init(_ pipe: Pipe, group: DispatchGroup) {
        group.enter()
        pipe.fileHandleForReading.readabilityHandler = { [state] handle in
            let chunk = handle.availableData
            let reachedTheEnd = state.withLock { state in
                guard !state.isFinished else { return false }
                if chunk.isEmpty {
                    state.isFinished = true
                    return true
                }
                state.data.append(chunk)
                return false
            }
            if reachedTheEnd {
                handle.readabilityHandler = nil
                group.leave()
            }
        }
    }

    var text: String {
        String(decoding: state.withLock { $0.data }, as: UTF8.self)
    }
}

private extension Duration {
    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return TimeInterval(seconds) + TimeInterval(attoseconds) / 1e18
    }
}
