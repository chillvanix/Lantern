//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
@testable import Lantern
import LanternHost
import LanternKit
import Testing

/// The Mac app's model with a real Android app: a workspace whose only source is adb finds
/// the app, its session fills every store the app serves, and the tools' actions reach the
/// app and come back. What the window shows is drawn from exactly these stores.
///
/// Runs only when `LANTERN_ANDROID_SERIAL` names a device or emulator with the Android demo
/// in the foreground (Android freezes apps in the background, and a frozen app never
/// answers). xcodebuild hands the test only variables prefixed with `TEST_RUNNER_`:
///
/// ```
/// cd android && ./gradlew :demo:installDebug && adb shell am start -n dev.lantern.demo/.MainActivity
/// cd Apps && TEST_RUNNER_LANTERN_ANDROID_SERIAL=emulator-5554 xcodebuild test -project Lantern.xcodeproj \
///     -scheme LanternMac -destination 'platform=macOS' -only-testing:LanternMacTests/AndroidSessionTests
/// ```
///
/// `LANTERN_ANDROID_PACKAGE` picks the app (default `dev.lantern.demo`). Channels the app
/// doesn't serve are listed in the output; `LANTERN_ANDROID_REQUIRE_ALL_CHANNELS=1` makes
/// each of them a failure, for when the Android SDK has every inspector.
@MainActor
@Suite("Android session", .serialized, .timeLimit(.minutes(1)), .enabled(if: AndroidTestDevice.serial != nil))
struct AndroidSessionTests {

    @Test func anAndroidAppBecomesASessionWithEveryChannelItServes() async throws {
        let workspace = Workspace(mocks: MockStore(fileURL: nil), sources: [AndroidSource(locator: { ADBLocator() })])
        do {
            try await checkEveryChannel(in: workspace)
        } catch {
            await workspace.stop()
            throw error
        }

        // Quitting removes the forward the session used, as Lantern's Quit does.
        await workspace.stop()
        let adb = ADB(executable: try #require(ADBLocator().locate()))
        let leftover = try await adb.forwards().filter { forward in
            forward.lanternSocketName.flatMap(AndroidAppSocket.init(name:))?.packageName == AndroidTestDevice.package
        }
        #expect(leftover.isEmpty)
    }

    // MARK: - Steps

    private func checkEveryChannel(in workspace: Workspace) async throws {
        let session = try await connect(in: workspace)
        let info = try #require(session.info)
        #expect(info.platform == .android)
        #expect(info.systemName == "Android")
        #expect(info.systemVersion.contains("(API "))
        #expect(session.route.map(\.source) == .android)
        try #require(!info.plugins.isEmpty, "The app serves no inspector at all")

        for plugin in info.plugins {
            switch plugin {
            case .defaults: try await checkDefaults(of: session)
            case .files: try await checkFiles(of: session)
            case .network: try await checkNetwork(of: session)
            case .logs: try await checkLogs(of: session)
            case .push: try await checkPush(of: session)
            default: Issue.record("\(plugin.rawValue): a plugin this version of Lantern doesn't know")
            }
        }

        let missing = Tool.allCases.compactMap(\.plugin).filter { !info.plugins.contains($0) }
        if !missing.isEmpty {
            let names = missing.map(\.rawValue).joined(separator: ", ")
            print("Android session: \(info.bundleID) doesn't serve \(names)")
            if AndroidTestDevice.requiresAllChannels { Issue.record("Not served: \(names)") }
        }
    }

    private func connect(in workspace: Workspace) async throws -> Session {
        let package = AndroidTestDevice.package
        var session: Session?
        let deadline = ContinuousClock.now + .seconds(20)
        while session == nil, ContinuousClock.now < deadline {
            await workspace.scan()
            _ = await eventually(within: .seconds(2)) { workspace.sessions.contains { $0.bundleID == package } }
            session = workspace.sessions.first { $0.bundleID == package && $0.hasLiveLink && $0.route?.serial == AndroidTestDevice.serial }
        }
        let silent = workspace.unresponsiveRoutes.routes
        return try #require(session, "\(package) didn't connect; listening but silent: \(silent). Is it in the foreground?")
    }

    /// The default suite (`<package>_preferences`) arrives on connect; a value set from the
    /// Mac is stored by the app, which sends the change back, and removing it leaves the app
    /// as it was.
    private func checkDefaults(of session: Session) async throws {
        try #require(await eventually { session.defaults.hasLoaded }, "No defaults snapshot")
        #expect(session.defaults.suite == nil)

        let key = "lantern.test.\(UUID().uuidString.prefix(8))"
        session.setDefault(key, to: .string("from the Mac"))
        #expect(await eventually { session.defaults.entries.contains { $0.key == key && $0.value == .string("from the Mac") } })
        session.removeDefault(key)
        #expect(await eventually { !session.defaults.entries.contains { $0.key == key } })
        #expect(session.defaults.writeError == nil)
    }

    /// The sandbox root is listed on connect, and a file in it can be previewed.
    private func checkFiles(of session: Session) async throws {
        try #require(await eventually { session.files.listing != nil }, "No files listing")
        let items = session.files.listing?.items ?? []
        #expect(!items.isEmpty)
        #expect(session.files.error == nil)

        if let directory = items.first(where: \.isDirectory) {
            session.openDirectory(directory.path)
            #expect(await eventually { session.files.listing?.path == directory.path && !session.files.isLoading })
        }
    }

    private func checkNetwork(of session: Session) async throws {
        // The history comes on connect and may be empty; clearing is answered with `cleared`.
        session.clearNetwork()
        #expect(await eventually { session.network.transactions.isEmpty })
    }

    private func checkLogs(of session: Session) async throws {
        session.clearLogs()
        #expect(await eventually { session.logs.entries.isEmpty })
    }

    /// The app reports its notification state on connect, and delivers a push it is sent.
    private func checkPush(of session: Session) async throws {
        try #require(await eventually { session.push.status != nil }, "No push status")
        #expect(session.pushRoute == .app)
        session.sendPush(PushTemplate.all(for: .fcm)[0].payload)
        #expect(await eventually(within: .seconds(15)) { session.push.sent.first?.result != .sending })
        #expect(session.push.sent.first.map { if case .delivered = $0.result { true } else { false } } == true,
                "\(String(describing: session.push.sent.first?.result))")
    }
}

/// The device and app named by the environment.
nonisolated enum AndroidTestDevice {
    static let serial = ProcessInfo.processInfo.environment["LANTERN_ANDROID_SERIAL"]
    static let package = ProcessInfo.processInfo.environment["LANTERN_ANDROID_PACKAGE"] ?? "dev.lantern.demo"
    static let requiresAllChannels = ProcessInfo.processInfo.environment["LANTERN_ANDROID_REQUIRE_ALL_CHANNELS"] == "1"
}

private extension AppRoute {
    var serial: String? {
        if case .adb(let serial, _) = self { serial } else { nil }
    }
}
