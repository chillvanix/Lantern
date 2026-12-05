//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// Why Lantern's agent can't run in an app, in words a person can act on.
public struct AndroidAgentError: LocalizedError, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}

/// Starts Lantern in Android apps built without the SDK, through Lantern's agent: the Android
/// counterpart of "Inspect a Simulator App…". Once the agent is in, the app listens like an
/// app with the SDK, and ``AndroidSource`` finds it the usual way (docs/protocol.md §2.3).
///
/// This is the adb sequence of docs/android-no-sdk.md, the same one the Kotlin host's
/// `AgentLauncher` runs: first every check (`am` says nothing when it can't attach an agent;
/// it starts the app without one), then the install into the app's `code_cache`, then the
/// start. Failures a person can fix are ``AndroidAgentError``s; adb's own are ``ADB/Failure``s.
public struct AndroidAgentLauncher: Sendable {
    /// Android 10, the first with `am start --attach-agent-bind`.
    public static let minimumAPILevel = 29

    /// The app's folder for the agent, relative to its data directory: emptied by Android
    /// when the app is updated, so an agent never outlives the build it was installed into.
    static let installDirectory = "code_cache/lantern"
    /// The shell user's scratch folder, which adb can write and `run-as` can read.
    private static let stagingParent = "/data/local/tmp"
    /// `am start -W` returns once the activity is drawn; a cold start of a big app is slow.
    private static let startTimeout: Duration = .seconds(60)

    private let adb: ADB
    private let bundle: AndroidAgentBundle

    public init(adb: ADB, bundle: AndroidAgentBundle) {
        self.adb = adb
        self.bundle = bundle
    }

    // MARK: - Finding apps

    /// The Android release the device runs.
    public func version(of serial: String) async throws -> AndroidVersion {
        let printed = try await adb.shell(AndroidVersion.command, on: serial)
        guard let version = AndroidVersion.parse(printed) else {
            throw AndroidAgentError("\(serial) didn't say which Android it runs (\(printed.trimmingCharacters(in: .whitespacesAndNewlines))).")
        }
        return version
    }

    /// The apps the user installed on the device, debuggable or not, sorted by package name.
    /// The ones that aren't debuggable are listed too, so a host can say why they can't be
    /// inspected instead of leaving them out without a word.
    public func installedApps(on serial: String) async throws -> [AndroidInstalledApp] {
        // A hundred `run-as` calls take a few seconds on a real phone.
        AndroidInstalledApp.parseListing(try await adb.shell(AndroidInstalledApp.listingCommand, on: serial, timeout: .seconds(60)))
    }

    // MARK: - Starting Lantern

    /// Installs the agent in the app and starts the app again with it, so that Lantern is in
    /// place before `Application.onCreate` and sees every request. The app's launcher
    /// activity is started, as tapping its icon would; its in-memory state is lost.
    public func relaunch(_ packageName: String, on serial: String) async throws {
        let abi = try await checkTarget(packageName, on: serial)
        let launchedActivity = AndroidLauncherActivity.parse(
            try await adb.shell(AndroidLauncherActivity.command(for: packageName), on: serial), packageName: packageName
        )
        guard let activity = launchedActivity else {
            throw AndroidAgentError("\(packageName) has no launcher activity to start. Start it yourself, then attach Lantern to it.")
        }
        let agent = try await install(in: packageName, abi: abi, on: serial)
        let printed = try await adb.shell(
            "am start -S -W --attach-agent-bind '\(agent)' -n '\(activity)'", on: serial, timeout: Self.startTimeout
        )
        let failure = printed.split(whereSeparator: \.isNewline).first { $0.hasPrefix("Error") }
        if let failure {
            let reason = failure.dropFirst("Error".count).drop { $0 == ":" || $0 == " " }
            throw AndroidAgentError("Android couldn't start \(packageName): \(reason)")
        }
    }

    /// Installs the agent in the app's running process. Lantern starts at once, without a
    /// restart, but OkHttp clients the app built before aren't recorded: that is why
    /// ``relaunch(_:on:)`` is the default. Attaching to an app that already runs the agent
    /// changes nothing.
    public func attach(_ packageName: String, on serial: String) async throws {
        let abi = try await checkTarget(packageName, on: serial)
        let pid = try await adb.shell("pidof \(packageName) || true", on: serial)
        guard !pid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AndroidAgentError("\(packageName) isn't running. Relaunch it with Lantern instead, or start it first.")
        }
        let agent = try await install(in: packageName, abi: abi, on: serial)
        _ = try await adb.shell("am attach-agent \(packageName) '\(agent)'", on: serial)
    }

    // MARK: - Steps

    /// Checks everything the agent needs before anything is copied or restarted, and returns
    /// the ABI the app's processes run as.
    private func checkTarget(_ packageName: String, on serial: String) async throws -> String {
        guard Self.isPackageName(packageName) else {
            throw AndroidAgentError("\"\(packageName)\" isn't an Android package name.")
        }
        let version = try await version(of: serial)
        guard version.apiLevel >= Self.minimumAPILevel else {
            throw AndroidAgentError(
                "\(serial) runs \(version.displayName); Lantern's agent needs Android 10 (API \(Self.minimumAPILevel)) or newer."
            )
        }
        let dump = try await adb.shell("dumpsys package \(packageName)", on: serial)
        guard let facts = AndroidPackageFacts.parse(dump, packageName: packageName) else {
            throw AndroidAgentError("\(packageName) isn't installed on \(serial).")
        }
        guard facts.isDebuggable else {
            throw AndroidAgentError("""
                \(packageName) isn't debuggable. Lantern runs only in debuggable builds, such as a debug build \
                type; install one, or add the Lantern SDK to it.
                """)
        }
        let abi: String
        if let primaryABI = facts.primaryABI {
            abi = primaryABI
        } else {
            abi = try await adb.shell("getprop ro.product.cpu.abi", on: serial).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard bundle.abis.contains(abi) else {
            throw AndroidAgentError(
                "\(packageName) runs as \(abi), and the agent has no build for it (only \(bundle.abis.sorted().joined(separator: ", ")))."
            )
        }
        return abi
    }

    /// Copies the agent into the app's own data directory, through `/data/local/tmp` and
    /// `run-as` (adb can't write there itself), and returns the argument `am` takes:
    /// `<library>=<bundle>`, absolute paths.
    ///
    /// `code_cache` is the one place both the app's linker namespace and its class loaders
    /// accept code from; the files end up read-only, as Android 14 requires of code an app
    /// loads at runtime.
    private func install(in packageName: String, abi: String, on serial: String) async throws -> String {
        let staging = "\(Self.stagingParent)/lantern-agent-\(packageName)"
        let library = AndroidAgentBundle.nativeAgentName
        let archive = AndroidAgentBundle.archiveName
        let directory = Self.installDirectory
        // Run as the app, in its data directory: replaces an earlier agent, then prints
        // that directory, which `am` needs as an absolute path.
        let script = [
            "rm -rf \(directory)",
            "mkdir -p \(directory)",
            "cp \(staging)/\(library) \(staging)/\(archive) \(directory)/",
            "chmod 400 \(directory)/\(library) \(directory)/\(archive)",
            "pwd",
        ].joined(separator: " && ")
        let printed: String
        do {
            try await adb.push(bundle.nativeAgent(for: abi), to: "\(staging)/\(library)", on: serial)
            try await adb.push(bundle.archive, to: "\(staging)/\(archive)", on: serial)
            printed = try await adb.shell("run-as \(packageName) sh -c '\(script)'", on: serial)
        } catch {
            await removeStaging(staging, on: serial)
            throw error
        }
        await removeStaging(staging, on: serial)
        guard let dataDirectory = printed.split(whereSeparator: \.isNewline).last.map(String.init), dataDirectory.hasPrefix("/") else {
            throw AndroidAgentError("Couldn't install Lantern's agent in \(packageName): run-as printed \"\(printed)\".")
        }
        return "\(dataDirectory)/\(directory)/\(library)=\(dataDirectory)/\(directory)/\(archive)"
    }

    /// Cleans up after an install, which has succeeded or failed by now: a leftover can't
    /// change that, so a failure here is ignored (the next install replaces the folder).
    private func removeStaging(_ staging: String, on serial: String) async {
        _ = try? await adb.shell("rm -rf \(staging)", on: serial)
    }

    /// Package names go into shell commands, so only what Android allows in one gets in:
    /// two or more dot-separated segments, each a letter followed by letters, digits or `_`.
    static func isPackageName(_ name: String) -> Bool {
        let segments = name.split(separator: ".", omittingEmptySubsequences: false)
        return segments.count >= 2 && segments.allSatisfy { segment in
            guard let first = segment.first, first.isASCII, first.isLetter else { return false }
            return segment.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }
        }
    }
}
