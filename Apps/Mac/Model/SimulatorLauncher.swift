//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import CryptoKit
import Foundation
import LanternHost

/// A booted iOS Simulator.
nonisolated struct SimulatorDevice: Identifiable, Hashable, Sendable {
    let udid: String
    let name: String
    /// "iOS 27.2"
    let system: String
    var id: String { udid }
}

/// An app the user installed on a Simulator (from Xcode or `simctl install`).
nonisolated struct SimulatorApp: Identifiable, Hashable, Sendable {
    let bundleID: String
    let name: String
    let bundlePath: String
    var id: String { bundleID }
}

/// "Relaunch with Lantern": starts an app built without the SDK with libLanternInject.dylib
/// inserted, so it shows up in the sidebar like any SDK app.
///
/// The Mac app carries the library gzipped (Scripts/build-inject.sh, Apps/project.yml) and
/// unpacks it to Application Support. A Simulator app runs as a Mac process, so it loads the
/// library straight from there, and the path stays the same across updates of Lantern, which
/// is what an Xcode scheme pointing at it needs.
enum SimulatorLauncher {
    nonisolated struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// `~/Library/Application Support/Lantern/libLanternInject.dylib`
    nonisolated static let installedLibraryURL = URL.applicationSupportDirectory.appending(path: "Lantern/libLanternInject.dylib")

    /// The "Capture all sessions" switch in the sheet; on unless turned off.
    static let interceptsAllSessionsKey = "inject.interceptsAllSessions"

    static var interceptsAllSessions: Bool {
        UserDefaults.standard.object(forKey: interceptsAllSessionsKey) as? Bool ?? true
    }

    /// The installed library, if this build of Lantern carries one and it's unpacked.
    static var libraryURL: URL? {
        guard Bundle.main.url(forResource: "libLanternInject.dylib", withExtension: "gz") != nil else { return nil }
        return FileManager.default.fileExists(atPath: installedLibraryURL.path) ? installedLibraryURL : nil
    }

    /// Unpacks the bundled library unless the same one is already installed. Replaces it with a
    /// rename, never in place: the kernel caches code signatures per file, and Simulator apps
    /// still running the old one would be killed ("Code Signature Invalid").
    @discardableResult
    nonisolated static func installLibrary() throws -> URL {
        guard let archive = Bundle.main.url(forResource: "libLanternInject.dylib", withExtension: "gz") else {
            throw Failure(message: "This build of Lantern doesn't include libLanternInject.dylib.")
        }
        let destination = installedLibraryURL
        let marker = destination.appendingPathExtension("sha256")
        let digest = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path), (try? String(contentsOf: marker, encoding: .utf8)) == digest {
            return destination
        }
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        let temporary = destination.deletingLastPathComponent().appending(path: ".libLanternInject-\(UUID().uuidString).dylib")
        defer { try? fileManager.removeItem(at: temporary) }
        guard fileManager.createFile(atPath: temporary.path, contents: nil), let output = try? FileHandle(forWritingTo: temporary) else {
            throw Failure(message: "Couldn't write to \(destination.deletingLastPathComponent().path).")
        }
        let gunzip = Process()
        gunzip.executableURL = URL(filePath: "/usr/bin/gunzip")
        gunzip.arguments = ["-c", archive.path]
        gunzip.standardOutput = output
        // Not `waitUntilExit()`, which can miss the exit on a background thread (see `Subprocess`).
        let ended = DispatchSemaphore(value: 0)
        gunzip.terminationHandler = { _ in ended.signal() }
        try gunzip.run()
        ended.wait()
        try output.close()
        guard gunzip.terminationStatus == 0 else { throw Failure(message: "Couldn't unpack libLanternInject.dylib.") }
        _ = try fileManager.replaceItemAt(destination, withItemAt: temporary)
        try digest.write(to: marker, atomically: true, encoding: .utf8)
        return destination
    }

    static func bootedDevices() async throws -> [SimulatorDevice] {
        let result = try await Simctl.run(["list", "devices", "booted", "--json"])
        guard result.status == 0 else { throw Failure(message: explain(result)) }
        return parseDevices(Data(result.output.utf8))
    }

    static func installedApps(on udid: String) async throws -> [SimulatorApp] {
        let result = try await Simctl.run(["listapps", udid])
        guard result.status == 0 else { throw Failure(message: explain(result)) }
        return parseApps(Data(result.output.utf8))
    }

    /// Bundle IDs of the apps running on the Simulator right now, system apps included.
    static func runningBundleIDs(on udid: String) async throws -> Set<String> {
        let result = try await Simctl.run(["spawn", udid, "launchctl", "list"])
        guard result.status == 0 else { throw Failure(message: explain(result)) }
        return SimulatorProcesses.runningBundleIDs(inLaunchctlList: result.output)
    }

    /// Quits the app if it's running and launches it again with Lantern inside.
    ///
    /// - Parameter interceptsAllSessions: Instrument every session the app creates (its own,
    ///   Alamofire's, Moya's), not only `URLSession.shared`. Needed for mocks to reach them;
    ///   bypasses certificate pinning done in a session delegate.
    static func relaunchWithLantern(_ bundleID: String, on udid: String, interceptsAllSessions: Bool) async throws {
        let library = try await Task.detached { try installLibrary() }.value
        // Fails when the app isn't running, which is fine.
        _ = try? await Simctl.run(["terminate", udid, bundleID])
        // A per-launch DYLD_INSERT_LIBRARIES (simctl strips the prefix) replaces anything set
        // for the whole Simulator, which is why this works where `launchctl setenv` doesn't.
        let result = try await Simctl.run(
            ["launch", udid, bundleID],
            environment: [
                "SIMCTL_CHILD_DYLD_INSERT_LIBRARIES": library.path,
                "SIMCTL_CHILD_LANTERN_INTERCEPT_ALL_SESSIONS": interceptsAllSessions ? "1" : "0",
            ]
        )
        guard result.status == 0 else { throw Failure(message: explain(result)) }
    }

    static func openSimulatorApp() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.iphonesimulator") else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    /// The app's home-screen icon from its bundle (Simulator builds keep the PNGs uncrushed).
    nonisolated static func icon(for app: SimulatorApp) -> NSImage? {
        let bundle = URL(filePath: app.bundlePath)
        guard let info = NSDictionary(contentsOf: bundle.appending(path: "Info.plist")) as? [String: Any] else { return nil }
        let icons = (info["CFBundleIcons"] as? [String: Any])?["CFBundlePrimaryIcon"] as? [String: Any]
        let names = (icons?["CFBundleIconFiles"] as? [String]) ?? []
        let files = (try? FileManager.default.contentsOfDirectory(atPath: app.bundlePath)) ?? []
        // Largest variant first: AppIcon60x60@3x.png, then @2x…
        for name in names.reversed() {
            let candidates = files.filter { $0.hasPrefix(name) && $0.hasSuffix(".png") }.sorted(by: >)
            if let file = candidates.first, let image = NSImage(contentsOf: bundle.appending(path: file)) {
                return image
            }
        }
        return nil
    }

    // MARK: - Parsing

    /// `simctl list devices booted --json`: `{"devices": {"<runtime id>": [{udid, name, state}]}}`.
    nonisolated static func parseDevices(_ data: Data) -> [SimulatorDevice] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let runtimes = root["devices"] as? [String: [[String: Any]]] else { return [] }
        var devices: [SimulatorDevice] = []
        for (runtime, entries) in runtimes {
            // The library is built for the iOS Simulator only (tvOS and visionOS are other platforms).
            guard let system = systemName(forRuntime: runtime), system.hasPrefix("iOS") else { continue }
            for entry in entries where (entry["state"] as? String) == "Booted" {
                guard let udid = entry["udid"] as? String, let name = entry["name"] as? String else { continue }
                devices.append(SimulatorDevice(udid: udid, name: name, system: system))
            }
        }
        return devices.sorted { ($0.name, $0.udid) < ($1.name, $1.udid) }
    }

    /// `com.apple.CoreSimulator.SimRuntime.iOS-27-2` → `iOS 27.2`.
    nonisolated static func systemName(forRuntime runtime: String) -> String? {
        guard let last = runtime.split(separator: ".").last else { return nil }
        let parts = last.split(separator: "-")
        guard let platform = parts.first, parts.count > 1 else { return nil }
        return "\(platform) \(parts.dropFirst().joined(separator: "."))"
    }

    /// `simctl listapps` prints an old-style property list keyed by bundle ID; keep the user's apps.
    nonisolated static func parseApps(_ data: Data) -> [SimulatorApp] {
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: [String: Any]] else { return [] }
        return root.compactMap { bundleID, entry -> SimulatorApp? in
            guard (entry["ApplicationType"] as? String) == "User", let path = entry["Path"] as? String else { return nil }
            // XCTest's UI-test runners are apps too, but nobody wants to inspect them.
            guard !bundleID.hasSuffix(".xctrunner") else { return nil }
            let name = (entry["CFBundleDisplayName"] as? String) ?? (entry["CFBundleName"] as? String) ?? bundleID
            return SimulatorApp(bundleID: bundleID, name: name, bundlePath: path)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private static func explain(_ result: Simctl.Result) -> String {
        let text = (result.errors + result.output).trimmingCharacters(in: .whitespacesAndNewlines)
        if text.contains("unable to find utility") {
            return "Xcode not found. Install Xcode or run `xcode-select -s` to point at it."
        }
        if text.contains("Invalid device state") || text.contains("Shutdown") {
            return "The Simulator isn't booted."
        }
        if text.contains("not installed") || text.contains("found nothing to launch") {
            return "The app isn't installed on this Simulator."
        }
        if text.contains("Code Signature Invalid") || text.contains("has since exited or crashed") {
            return "The app quit right after launch. Try again; if it keeps happening, the app may not work with an inserted library."
        }
        return text.isEmpty ? "simctl exited with status \(result.status)" : text
    }
}
