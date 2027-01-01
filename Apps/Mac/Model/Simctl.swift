//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost

/// Runs `xcrun simctl`, finding an installed Xcode when `xcode-select` points elsewhere.
enum Simctl {
    typealias Result = Subprocess.Output

    nonisolated struct TimedOut: LocalizedError {
        let command: String
        var errorDescription: String? { "The Simulator didn't answer (simctl \(command)). Restarting it usually helps." }
    }

    /// - Parameter environment: added to the inherited environment (e.g. `SIMCTL_CHILD_…`,
    ///   which simctl hands to the launched app without the prefix).
    /// - Parameter timeout: long enough for a Simulator that's busy booting; one that hangs would
    ///   otherwise keep the caller, and everything after it, waiting for good.
    static func run(_ arguments: [String], environment: [String: String] = [:], timeout: TimeInterval = 60) async throws -> Result {
        do {
            return try await Subprocess.run(
                URL(filePath: "/usr/bin/xcrun"), arguments: ["simctl"] + arguments,
                environment: developerEnvironment().merging(environment) { $1 }, timeout: timeout
            )
        } catch is Subprocess.TimedOut {
            throw TimedOut(command: arguments.first ?? "")
        }
    }

    /// Whether an Xcode is installed, so `xcrun simctl` can run. Without one there are no
    /// Simulators, and `xcrun` would offer to install the command line tools instead. Worked
    /// out once: it's asked every few seconds.
    static let hasXcode = xcodeDeveloperDirectory() != nil

    /// The Xcode to run `simctl` from: `DEVELOPER_DIR` if set, else the selected one if it's an
    /// app (`xcode-select` often points at the Command Line Tools, which have no `simctl`),
    /// else one in /Applications, preferring the plain "Xcode.app" (usually the release).
    private static func xcodeDeveloperDirectory() -> String? {
        if let directory = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] { return directory }
        let selected = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")) ?? ""
        if selected.contains(".app/") { return selected }
        let applications = (try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []
        let xcodes = applications.filter { $0.hasPrefix("Xcode") && $0.hasSuffix(".app") }.sorted()
        return (xcodes.first { $0 == "Xcode.app" } ?? xcodes.last).map { "/Applications/\($0)/Contents/Developer" }
    }

    /// The environment for `xcrun`: pointed at the Xcode above, which is the selected one when
    /// that's an app (so nothing changes) and otherwise an installed one.
    private static func developerEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        if environment["DEVELOPER_DIR"] == nil, let directory = xcodeDeveloperDirectory() {
            environment["DEVELOPER_DIR"] = directory
        }
        return environment
    }
}
