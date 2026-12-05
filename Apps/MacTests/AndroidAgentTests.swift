//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
@testable import Lantern
import LanternHost
import LanternKit
import Testing

extension AndroidDeviceTests {
    /// "Inspect an Android App…" end to end: the Mac app unpacks the agent it carries, starts a
    /// debuggable app that has no Lantern code in it (Brew NoSDK) with the agent inside, and the
    /// app becomes a live, selected session whose stores fill with what the app does at launch.
    /// The same path the sheet and the `android_relaunch_with_lantern` tool take.
    ///
    /// Runs only when `LANTERN_ANDROID_SERIAL` names a device or emulator with Brew NoSDK
    /// installed, and on a Lantern built with the agent (a JDK and the Android SDK at build time):
    ///
    /// ```
    /// cd android && ./gradlew :demo-nosdk:installDebug :demo-nosdk:installNonDebuggable
    /// cd Apps && TEST_RUNNER_LANTERN_ANDROID_SERIAL=emulator-5554 xcodebuild test -project Lantern.xcodeproj \
    ///     -scheme LanternMac -destination 'platform=macOS' -only-testing:LanternMacTests/AndroidDeviceTests/AndroidAgentTests
    /// ```
    ///
    /// `LANTERN_ANDROID_NOSDK_PACKAGE` picks the app (default `dev.lantern.demo.nosdk`). The test
    /// restarts that app; it never installs or removes anything.
    @MainActor
    @Suite("Android app without the SDK", .serialized, .timeLimit(.minutes(3)), .enabled(if: AndroidTestDevice.serial != nil))
    struct AndroidAgentTests {
        private static let package = ProcessInfo.processInfo.environment["LANTERN_ANDROID_NOSDK_PACKAGE"] ?? "dev.lantern.demo.nosdk"

        @Test func relaunchingAnAppWithoutTheSDKMakesALiveSelectedSession() async throws {
            let serial = try #require(AndroidTestDevice.serial)
            try #require(AndroidAgent.bundledArchive != nil, "This Lantern was built without the Android agent (no JDK or Android SDK)")
            let device = try #require(try await AndroidAgent.devices().first { $0.serial == serial }, "\(serial) isn't online")
            let app = try #require(device.apps.first { $0.packageName == Self.package }, "Install it: ./gradlew :demo-nosdk:installDebug")
            #expect(app.isDebuggable)

            let workspace = Workspace(mocks: MockStore(fileURL: nil), sources: [AndroidSource(locator: { ADBLocator() })])
            do {
                let started = Date.now
                try await workspace.startLantern(inAndroidApp: Self.package, on: serial, attaching: false)
                let session = try await connectedSession(in: workspace, on: serial, after: started)
                try await checkWhatTheAppDidAtLaunch(session)
                #expect(workspace.selection == session.id, "The app Lantern started is selected")
            } catch {
                await workspace.stop()
                throw error
            }
            await workspace.stop()
        }

        /// `am` would start such an app without the agent and say nothing; Lantern refuses first.
        @Test func aNonDebuggableBuildIsRefusedWithItsReason() async throws {
            let serial = try #require(AndroidTestDevice.serial)
            try #require(AndroidAgent.bundledArchive != nil, "This Lantern was built without the Android agent")
            let nonDebuggable = "\(Self.package).nondebuggable"
            let device = try #require(try await AndroidAgent.devices().first { $0.serial == serial })
            let app = try #require(device.apps.first { $0.packageName == nonDebuggable }, "Install it: ./gradlew :demo-nosdk:installNonDebuggable")
            #expect(!app.isDebuggable)

            let workspace = Workspace(mocks: MockStore(fileURL: nil), sources: [])
            await #expect {
                try await workspace.startLantern(inAndroidApp: nonDebuggable, on: serial, attaching: false)
            } throws: { error in
                (error as? AndroidAgentError)?.message.contains("isn't debuggable") == true
            }
        }

        // MARK: - Steps

        /// Scans as the workspace's loop would until the app, started after `date`, says hello.
        private func connectedSession(in workspace: Workspace, on serial: String, after date: Date) async throws -> Session {
            let deadline = ContinuousClock.now + .seconds(30)
            while ContinuousClock.now < deadline {
                await workspace.scan()
                if let session = await workspace.connectedSession(
                    bundleID: Self.package, on: .android(serial: serial), after: date, timeout: .seconds(1)
                ) {
                    return session
                }
            }
            let silent = workspace.unresponsiveRoutes.routes
            Issue.record("\(Self.package) didn't connect after the relaunch; listening but silent: \(silent)")
            throw CancellationError()
        }

        /// Brew NoSDK counts its launches in its default preferences, logs a line from
        /// `Application.onCreate` and fetches recipes through an OkHttp client built there:
        /// each reaches its store through the agent, as with the SDK.
        private func checkWhatTheAppDidAtLaunch(_ session: Session) async throws {
            let info = try #require(session.info)
            #expect(info.platform == .android)
            #expect(session.hasLiveLink)
            #expect(Set(info.plugins).isSuperset(of: [.defaults, .network, .logs, .files, .push]))

            #expect(await eventually(within: .seconds(15)) {
                session.defaults.entries.contains { $0.key == "launchCount" }
            }, "The default preferences didn't arrive")
            #expect(await eventually(within: .seconds(15)) {
                session.logs.entries.contains { $0.category == "Brew" && $0.message.contains("Brew NoSDK started") }
            }, "The line from Application.onCreate didn't arrive")
            // Recorded whether or not the emulator is online: a failed request is a row too.
            #expect(await eventually(within: .seconds(20)) {
                session.network.transactions.contains { $0.url.contains("dummyjson.com/recipes") && $0.state != .pending }
            }, "The OkHttp request made at launch wasn't recorded")
        }
    }
}
