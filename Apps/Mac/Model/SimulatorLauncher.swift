//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import Foundation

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
/// The Mac app's bundle carries the library (Scripts/build-inject.sh). A Simulator app runs
/// as a Mac process, so it loads the library straight from there.
enum SimulatorLauncher {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static var libraryURL: URL? {
        let url = Bundle.main.privateFrameworksURL?.appending(path: "libLanternInject.dylib")
        return url.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    static func bootedDevices() async throws -> [SimulatorDevice] {
        let result = try await Simctl.run(["list", "devices", "booted", "--json"])
        guard result.status == 0 else { throw Failure(message: explain(result.output, status: result.status)) }
        return parseDevices(Data(result.output.utf8))
    }

    static func installedApps(on udid: String) async throws -> [SimulatorApp] {
        let result = try await Simctl.run(["listapps", udid])
        guard result.status == 0 else { throw Failure(message: explain(result.output, status: result.status)) }
        return parseApps(Data(result.output.utf8))
    }

    /// Quits the app if it's running and launches it again with Lantern inside.
    static func relaunchWithLantern(_ bundleID: String, on udid: String) async throws {
        guard let library = libraryURL else {
            throw Failure(message: "This build of Lantern doesn't include libLanternInject.dylib.")
        }
        // Fails when the app isn't running, which is fine.
        _ = try? await Simctl.run(["terminate", udid, bundleID])
        // A per-launch DYLD_INSERT_LIBRARIES (simctl strips the prefix) replaces anything set
        // for the whole Simulator, which is why this works where `launchctl setenv` doesn't.
        let result = try await Simctl.run(
            ["launch", udid, bundleID],
            environment: ["SIMCTL_CHILD_DYLD_INSERT_LIBRARIES": library.path]
        )
        guard result.status == 0 else { throw Failure(message: explain(result.output, status: result.status)) }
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

    private static func explain(_ output: String, status: Int32) -> String {
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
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
        return text.isEmpty ? "simctl exited with status \(status)" : text
    }
}
