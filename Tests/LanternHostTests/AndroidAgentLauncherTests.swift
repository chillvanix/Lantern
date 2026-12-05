//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternHost

@Suite("Starting Lantern's agent in Android apps")
struct AndroidAgentLauncherTests {
    private static let package = "dev.lantern.demo.nosdk"
    private static let agent = "/data/user/0/dev.lantern.demo.nosdk/code_cache/lantern"

    private let device = FakeAgentDevice(.init(apps: [Self.package: .init()]))
    private let bundle: AndroidAgentBundle

    init() throws {
        bundle = try TemporaryBundle.make(abis: ["arm64-v8a", "x86_64"])
    }

    private var launcher: AndroidAgentLauncher { AndroidAgentLauncher(adb: device.adb, bundle: bundle) }

    // MARK: Relaunch and attach

    /// The sequence of docs/android-no-sdk.md: checks, the install through /data/local/tmp
    /// and run-as, the start with the agent bound, and the staging folder removed.
    @Test func relaunchRunsTheDocumentedSequence() async throws {
        try await launcher.relaunch(Self.package, on: "emulator-5554")

        let staging = "/data/local/tmp/lantern-agent-\(Self.package)"
        #expect(device.shellCommands == [
            "getprop ro.build.version.release; getprop ro.build.version.sdk",
            "dumpsys package \(Self.package)",
            "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER \(Self.package)",
            "run-as \(Self.package) sh -c 'rm -rf code_cache/lantern && mkdir -p code_cache/lantern && "
                + "cp \(staging)/liblantern_agent.so \(staging)/lantern-agent.apk code_cache/lantern/ && "
                + "chmod 400 code_cache/lantern/liblantern_agent.so code_cache/lantern/lantern-agent.apk && pwd'",
            "rm -rf \(staging)",
            "am start -S -W --attach-agent-bind '\(Self.agent)/liblantern_agent.so=\(Self.agent)/lantern-agent.apk' "
                + "-n '\(Self.package)/.MainActivity'",
        ])
        #expect(device.pushedPaths == ["\(staging)/liblantern_agent.so", "\(staging)/lantern-agent.apk"])
        let pushedFiles = device.commands.filter { $0.contains("push") }.map { $0[3] }
        #expect(pushedFiles == [bundle.nativeAgent(for: "arm64-v8a").path, bundle.archive.path])
    }

    @Test func attachJoinsTheRunningProcess() async throws {
        device.update { $0.apps[Self.package]?.isRunning = true }

        try await launcher.attach(Self.package, on: "emulator-5554")

        #expect(device.shellCommands.last == "am attach-agent \(Self.package) '\(Self.agent)/liblantern_agent.so=\(Self.agent)/lantern-agent.apk'")
        #expect(!device.shellCommands.contains { $0.hasPrefix("am start") }, "attaching never restarts the app")
    }

    @Test func attachingToAnAppThatIsntRunningSaysToRelaunch() async {
        await #expect(throws: AndroidAgentError("\(Self.package) isn't running. Relaunch it with Lantern instead, or start it first.")) {
            try await launcher.attach(Self.package, on: "emulator-5554")
        }
        #expect(device.pushedPaths.isEmpty)
    }

    /// An app without native code runs as the device's primary ABI.
    @Test func anAppWithoutNativeCodeGetsTheDevicesABI() async throws {
        device.update { model in
            model.apps[Self.package]?.abi = nil
            model.cpuABI = "x86_64"
        }

        try await launcher.relaunch(Self.package, on: "emulator-5554")

        #expect(device.commands.first { $0.contains("push") }?[3] == bundle.nativeAgent(for: "x86_64").path)
    }

    // MARK: Refusals

    /// `am` would start such an app without the agent and say nothing, so the launcher
    /// refuses it before copying anything.
    @Test func aNonDebuggableAppIsRefusedWithItsReason() async {
        device.update { $0.apps[Self.package]?.isDebuggable = false }

        await #expect(throws: AndroidAgentError("""
            \(Self.package) isn't debuggable. Lantern runs only in debuggable builds, such as a debug build \
            type; install one, or add the Lantern SDK to it.
            """)) {
            try await launcher.relaunch(Self.package, on: "emulator-5554")
        }
        #expect(device.pushedPaths.isEmpty)
        #expect(!device.shellCommands.contains { $0.hasPrefix("am ") })
    }

    @Test func refusalsNameWhatIsMissing() async {
        await #expect(throws: AndroidAgentError("coffee.brew isn't installed on emulator-5554.")) {
            try await launcher.relaunch("coffee.brew", on: "emulator-5554")
        }

        device.update { $0.apps[Self.package]?.launcherActivity = nil }
        await #expect(throws: AndroidAgentError(
            "\(Self.package) has no launcher activity to start. Start it yourself, then attach Lantern to it."
        )) {
            try await launcher.relaunch(Self.package, on: "emulator-5554")
        }

        device.update { $0.apps[Self.package]?.abi = "riscv64" }
        await #expect(throws: AndroidAgentError(
            "\(Self.package) runs as riscv64, and the agent has no build for it (only arm64-v8a, x86_64)."
        )) {
            try await launcher.attach(Self.package, on: "emulator-5554")
        }
        #expect(device.pushedPaths.isEmpty)
    }

    @Test func androidOlderThanTenIsRefused() async {
        device.update { model in
            model.release = "9"
            model.apiLevel = 28
        }
        await #expect(throws: AndroidAgentError(
            "emulator-5554 runs Android 9 (API 28); Lantern's agent needs Android 10 (API 29) or newer."
        )) {
            try await launcher.relaunch(Self.package, on: "emulator-5554")
        }
    }

    /// Package names are part of shell commands; anything else never reaches the device.
    @Test func onlyPackageNamesReachTheShell() async {
        for name in ["brew", "dev.lantern; reboot", "dev..lantern", "dev.1lantern", "dev.lantern.é"] {
            await #expect(throws: AndroidAgentError("\"\(name)\" isn't an Android package name.")) {
                try await launcher.relaunch(name, on: "emulator-5554")
            }
        }
        #expect(device.commands.isEmpty)
        #expect(AndroidAgentLauncher.isPackageName("dev.lantern.demo_2"))
    }

    @Test func aFailedStartSaysWhatAndroidSaid() async {
        device.update { $0.startError = "Error: Activity class {dev.lantern.demo.nosdk/.MainActivity} does not exist." }

        await #expect(throws: AndroidAgentError(
            "Android couldn't start \(Self.package): Activity class {dev.lantern.demo.nosdk/.MainActivity} does not exist."
        )) {
            try await launcher.relaunch(Self.package, on: "emulator-5554")
        }
    }

    /// A failed copy leaves nothing behind in /data/local/tmp.
    @Test func aFailedInstallStillRemovesTheStagingFolder() async {
        device.update { $0.pushFails = true }

        await #expect(throws: ADB.Failure.self) {
            try await launcher.relaunch(Self.package, on: "emulator-5554")
        }
        #expect(device.shellCommands.last == "rm -rf /data/local/tmp/lantern-agent-\(Self.package)")
    }

    // MARK: Listing

    @Test func listsEveryUserAppWithWhatTheAgentCanDo() async throws {
        device.update { model in
            model.apps["dev.lantern.demo.nosdk.nondebuggable"] = .init(isDebuggable: false)
            model.apps[Self.package]?.isRunning = true
        }

        let apps = try await device.adb.installedApps(on: "emulator-5554")

        #expect(apps == [
            AndroidInstalledApp(packageName: Self.package, isDebuggable: true, isRunning: true),
            AndroidInstalledApp(packageName: "dev.lantern.demo.nosdk.nondebuggable", isDebuggable: false, isRunning: false),
        ])
        #expect(device.shellCommands == [AndroidInstalledApp.listingCommand])
        #expect(try await device.adb.androidVersion(on: "emulator-5554").displayName == "Android 16 (API 36)")
    }
}

@Suite("What the device prints for the agent")
struct AndroidAgentOutputTests {
    /// Captured from an API 36 emulator.
    @Test func readsTheAppListing() {
        let printed = """
            dev.lantern.demo.nosdk debuggable running
            app.granu debuggable -
            dev.lantern.demo.nosdk.nondebuggable - -
            WARNING: linker: something unrelated
            """
        #expect(AndroidInstalledApp.parseListing(printed) == [
            AndroidInstalledApp(packageName: "app.granu", isDebuggable: true, isRunning: false),
            AndroidInstalledApp(packageName: "dev.lantern.demo.nosdk", isDebuggable: true, isRunning: true),
            AndroidInstalledApp(packageName: "dev.lantern.demo.nosdk.nondebuggable", isDebuggable: false, isRunning: false),
        ])
    }

    @Test func readsPackageFactsFromTheirOwnSection() {
        let dump = """
            Activity Resolver Table:
                  6f1e0aa dev.lantern.demo.nosdk/.MainActivity filter 9a3c1d2
              Package [dev.lantern.demo.nosdk.withsdk] (1):
                primaryCpuAbi=x86
                pkgFlags=[ DEBUGGABLE HAS_CODE ]
              Package [dev.lantern.demo.nosdk] (7d41993):
                primaryCpuAbi=arm64-v8a
                pkgFlags=[ HAS_CODE ALLOW_CLEAR_USER_DATA ]
            """
        #expect(AndroidPackageFacts.parse(dump, packageName: "dev.lantern.demo.nosdk")
            == AndroidPackageFacts(isDebuggable: false, primaryABI: "arm64-v8a"))
        #expect(AndroidPackageFacts.parse("  Package [a.b] (1):\n    primaryCpuAbi=null\n    pkgFlags=[ DEBUGGABLE ]", packageName: "a.b")
            == AndroidPackageFacts(isDebuggable: true, primaryABI: nil))
        #expect(AndroidPackageFacts.parse("Unable to find package: a.b", packageName: "a.b") == nil)
    }

    @Test func readsTheVersionAndTheLauncherActivity() {
        #expect(AndroidVersion.parse("16\n36\n") == AndroidVersion(release: "16", apiLevel: 36))
        #expect(AndroidVersion.parse("16\n\n") == nil)
        let resolved = "priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=false\ndev.lantern.demo.nosdk/.MainActivity\n"
        #expect(AndroidLauncherActivity.parse(resolved, packageName: "dev.lantern.demo.nosdk") == "dev.lantern.demo.nosdk/.MainActivity")
        #expect(AndroidLauncherActivity.parse("No activity found\n", packageName: "dev.lantern.demo.nosdk") == nil)
    }
}

@Suite("Unpacking the Android agent")
struct AndroidAgentBundleTests {
    private let parent = FileManager.default.temporaryDirectory.appending(path: "lantern-agent-tests-\(UUID().uuidString)")

    /// With the real `unzip`, from an archive laid out as `:agent:agentBundle` builds it.
    @Test func unpacksEachABIsAgentOnceAndKeepsOnlyTheCurrentVersion() async throws {
        defer { try? FileManager.default.removeItem(at: parent) }
        let first = try await TemporaryBundle.archive(abis: ["arm64-v8a", "x86_64"], marker: "1")
        let runner = CountingRunner()

        let bundle = try await AndroidAgentBundle.unpack(first, into: parent, runner: runner)
        #expect(bundle.abis == ["arm64-v8a", "x86_64"])
        #expect(try Data(contentsOf: bundle.nativeAgent(for: "x86_64")) == Data("x86_64 agent 1".utf8))
        #expect(try Data(contentsOf: bundle.archive) == Data(contentsOf: first))

        // The same archive again: found complete, nothing unpacked.
        #expect(try await AndroidAgentBundle.unpack(first, into: parent, runner: runner) == bundle)
        #expect(runner.count == 1)

        // A newer Lantern's archive: its own folder, and the old one goes.
        let second = try await TemporaryBundle.archive(abis: ["arm64-v8a"], marker: "2")
        let newer = try await AndroidAgentBundle.unpack(second, into: parent, runner: runner)
        #expect(newer.directory != bundle.directory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: parent.path) == [newer.directory.lastPathComponent])
    }

    @Test func anArchiveWithoutAgentsIsRefused() async throws {
        defer { try? FileManager.default.removeItem(at: parent) }
        let empty = try await TemporaryBundle.archive(abis: [], marker: "none")
        await #expect(throws: (any Error).self) {
            try await AndroidAgentBundle.unpack(empty, into: parent)
        }
    }

    /// Counts the commands it runs, and runs them for real.
    private final class CountingRunner: CommandRunner, @unchecked Sendable {
        private let lock = NSLock()
        private var runs = 0
        var count: Int { lock.withLock { runs } }

        func run(_ executable: URL, arguments: [String], timeout: Duration) async throws -> CommandResult {
            lock.withLock { runs += 1 }
            return try await ProcessCommandRunner().run(executable, arguments: arguments, timeout: timeout)
        }
    }
}

/// Agent bundles for tests, in the temporary directory.
enum TemporaryBundle {
    /// An unpacked bundle with stand-in files.
    static func make(abis: [String]) throws -> AndroidAgentBundle {
        let directory = FileManager.default.temporaryDirectory.appending(path: "lantern-agent-\(UUID().uuidString)")
        try write(abis: abis, marker: "", into: directory)
        try Data("apk".utf8).write(to: directory.appending(path: AndroidAgentBundle.archiveName))
        return try AndroidAgentBundle(directory: directory)
    }

    /// A zip archive shaped like `lantern-agent.apk`: `classes.dex`, and `lib/<abi>/liblantern_agent.so`.
    static func archive(abis: [String], marker: String) async throws -> URL {
        let contents = FileManager.default.temporaryDirectory.appending(path: "lantern-agent-src-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: contents) }
        try write(abis: abis, marker: marker, into: contents)
        try Data("dex \(marker)".utf8).write(to: contents.appending(path: "classes.dex"))
        let archive = FileManager.default.temporaryDirectory.appending(path: "lantern-agent-\(UUID().uuidString).apk")
        let zipped = try await ProcessCommandRunner().run(
            URL(filePath: "/bin/sh"), arguments: ["-c", "cd '\(contents.path)' && /usr/bin/zip -qr '\(archive.path)' ."], timeout: .seconds(30)
        )
        guard zipped.status == 0 else { throw AndroidAgentBundle.Failure(message: zipped.error) }
        return archive
    }

    private static func write(abis: [String], marker: String, into directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for abi in abis {
            let folder = directory.appending(path: "lib/\(abi)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let contents = marker.isEmpty ? "\(abi) agent" : "\(abi) agent \(marker)"
            try Data(contents.utf8).write(to: folder.appending(path: AndroidAgentBundle.nativeAgentName))
        }
    }
}
