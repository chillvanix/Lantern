//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

#if os(macOS)
import Darwin
import Foundation
import Synchronization

/// Runs a command-line tool to its end, or until it has taken too long.
///
/// The waiting happens on dispatch queues: it blocks threads, and Swift's own pool has only one
/// per core, so a few hung tools would stop everything else, the timeout included.
public enum Subprocess {
    public struct Output: Sendable {
        public let status: Int32
        public let output: String
        /// What it printed to its error output: warnings, or why it failed.
        public let errors: String
    }

    public struct TimedOut: Error {}

    public static func run(
        _ executable: URL, arguments: [String], environment: [String: String], timeout: TimeInterval
    ) async throws -> Output {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = environment
        // Apart, so that a warning doesn't end up in the middle of the JSON.
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        // Not `waitUntilExit()`: on a background thread it misses about one exit in ten when several
        // tools run at once, and then waits for good.
        let ending = DispatchGroup()
        ending.enter()
        process.terminationHandler = { _ in ending.leave() }
        do {
            try process.run()
        } catch {
            ending.leave() // Never started, so it never ends; a group let go of while entered crashes.
            throw error
        }

        return try await withCheckedThrowingContinuation { continuation in
            let answer = Answer(continuation)
            let queue = DispatchQueue.global()

            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + timeout)
            timer.setEventHandler {
                // Answered first: a child of the tool's may hold its pipes open long after it's gone.
                answer.give(.failure(TimedOut()))
                process.terminate()
                queue.asyncAfter(deadline: .now() + 2) {
                    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
                }
            }
            timer.resume()

            // Read until the end while it runs: a child blocked on a full pipe never exits.
            let parts = Parts()
            queue.async(group: ending) {
                let data = output.fileHandleForReading.readDataToEndOfFile()
                parts.output.withLock { $0 = data }
            }
            queue.async(group: ending) {
                let data = errors.fileHandleForReading.readDataToEndOfFile()
                parts.errors.withLock { $0 = data }
            }
            ending.notify(queue: queue) {
                timer.cancel()
                answer.give(.success(Output(
                    status: process.terminationStatus,
                    output: String(decoding: parts.output.withLock { $0 }, as: UTF8.self),
                    errors: String(decoding: parts.errors.withLock { $0 }, as: UTF8.self)
                )))
            }
        }
    }

    /// Resumes the caller once, with whichever comes first: the result or the timeout.
    private final class Answer: Sendable {
        private let continuation: Mutex<CheckedContinuation<Output, any Error>?>

        init(_ continuation: CheckedContinuation<Output, any Error>) {
            self.continuation = Mutex(continuation)
        }

        func give(_ result: Result<Output, any Error>) {
            let waiting = continuation.withLock { continuation in
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(with: result)
        }
    }

    private final class Parts: Sendable {
        let output = Mutex(Data())
        let errors = Mutex(Data())
    }
}
#endif
