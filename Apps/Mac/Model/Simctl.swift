//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// Runs `xcrun simctl`, finding an installed Xcode when `xcode-select` points elsewhere.
enum Simctl {
    nonisolated struct Result: Sendable {
        let status: Int32
        let output: String
    }

    /// - Parameter environment: added to the inherited environment (e.g. `SIMCTL_CHILD_…`,
    ///   which simctl hands to the launched app without the prefix).
    static func run(_ arguments: [String], environment: [String: String] = [:]) async throws -> Result {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/xcrun")
        process.arguments = ["simctl"] + arguments
        process.environment = developerEnvironment().merging(environment) { $1 }
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        // Read until EOF while it runs: `listapps` prints far more than a pipe buffers, and a
        // child blocked on a full pipe never exits.
        return await Task.detached {
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return Result(status: process.terminationStatus, output: String(decoding: output, as: UTF8.self))
        }.value
    }

    /// Whether an Xcode is installed, so `xcrun simctl` can run: the selected developer
    /// directory is in an app, or one sits in /Applications. Without it there are no Simulators,
    /// and `xcrun` would offer to install the command line tools instead.
    static var hasXcode: Bool {
        let selected = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")) ?? ""
        if selected.contains(".app/") { return true }
        let applications = (try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []
        return applications.contains { $0.hasPrefix("Xcode") && $0.hasSuffix(".app") }
    }

    /// `xcode-select` often points at the Command Line Tools, which have no `simctl`.
    /// In that case point `DEVELOPER_DIR` at an installed Xcode.
    private static func developerEnvironment() -> [String: String] {
        var environment = ProcessInfo.processInfo.environment
        guard environment["DEVELOPER_DIR"] == nil else { return environment }
        let selected = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link")) ?? ""
        guard !selected.contains(".app/") else { return environment }
        let applications = (try? FileManager.default.contentsOfDirectory(atPath: "/Applications")) ?? []
        let xcodes = applications.filter { $0.hasPrefix("Xcode") && $0.hasSuffix(".app") }.sorted()
        // Prefer the plain "Xcode.app" (usually the release), else the last-sorted one.
        if let xcode = xcodes.first(where: { $0 == "Xcode.app" }) ?? xcodes.last {
            environment["DEVELOPER_DIR"] = "/Applications/\(xcode)/Contents/Developer"
        }
        return environment
    }
}
