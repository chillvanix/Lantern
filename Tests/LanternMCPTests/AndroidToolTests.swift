//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import LanternMCP
import Testing

/// The Android side of the catalog: the android_* tools, and the general tools answering for
/// an Android session in Android's terms (its value kinds, log origins and push format).
@Suite("MCP tools for Android apps", .timeLimit(.minutes(1)))
@MainActor
struct AndroidToolTests {
    let session = FakeSession.android()
    let inspector: FakeInspector
    let harness: ServerHarness

    init() {
        inspector = FakeInspector(sessions: [session])
        harness = ServerHarness(inspector: inspector)
    }

    private static let emulator = AndroidDevice(
        serial: "emulator-5554", name: "sdk gphone64 arm64", system: "Android 16 (API 36)", isEmulator: true,
        apps: [
            AndroidDevice.App(packageName: "dev.lantern.demo", isDebuggable: true, isRunning: true),
            AndroidDevice.App(packageName: "dev.lantern.demo.nosdk.nondebuggable", isDebuggable: false, isRunning: false),
        ]
    )

    // MARK: android_*

    @Test func appsListLinksAppsToLiveSessionsOnTheSameDevice() async {
        inspector.androidDevices = [Self.emulator]

        let devices = await harness.call("android_apps_list")["devices"]?.array ?? []

        #expect(devices.first?["serial"] == "emulator-5554")
        #expect(devices.first?["system"] == "Android 16 (API 36)")
        #expect(devices.first?["is_emulator"] == true)
        let apps = devices.first?["apps"]?.array ?? []
        #expect(apps.map { $0["app_id"] } == ["dev.lantern.demo", "dev.lantern.demo.nosdk.nondebuggable"])
        #expect(apps.first?["live_session_id"] == .string(session.id.uuidString))
        #expect(apps.last?["debuggable"] == false)
        #expect(apps.last?["live_session_id"] == .null)
    }

    /// The same package on another device is another app.
    @Test func aSessionOnAnotherDeviceIsntLinked() async {
        session.adbSerial = "R5CT1234"
        inspector.androidDevices = [Self.emulator]

        let apps = await harness.call("android_apps_list")["devices"]?.array.first?["apps"]?.array ?? []

        #expect(apps.first?["live_session_id"] == .null)
    }

    @Test func relaunchUsesTheOnlyDeviceAndReturnsTheSession() async {
        inspector.androidDevices = [Self.emulator]

        let started = await harness.call("android_relaunch_with_lantern", ["app_id": "dev.lantern.demo"])

        #expect(started["serial"] == "emulator-5554")
        #expect(started["mode"] == "relaunch")
        #expect(started["session"]?["adb_serial"] == "emulator-5554")
        #expect(started["session"]?["platform"] == "android")
        #expect(started["note"] == .null)
        #expect(inspector.androidStarts.map(\.attaching) == [false])
    }

    @Test func attachIsAMode() async {
        inspector.androidDevices = [Self.emulator]

        let started = await harness.call("android_relaunch_with_lantern", ["app_id": "dev.lantern.demo", "serial": "emulator-5554", "mode": "attach"])

        #expect(started["mode"] == "attach")
        #expect(inspector.androidStarts.map(\.attaching) == [true])
        let unknown = await harness.call("android_relaunch_with_lantern", ["app_id": "dev.lantern.demo", "mode": "inject"])
        #expect(unknown.isError && unknown.text.contains("\"attach\""))
    }

    @Test func aDeviceMustBeNamedWhenSeveralAreConnected() async {
        var phone = Self.emulator
        phone.serial = "R5CT1234"
        inspector.androidDevices = [Self.emulator, phone]

        let reply = await harness.call("android_relaunch_with_lantern", ["app_id": "dev.lantern.demo"])

        #expect(reply.isError && reply.text.contains("pass serial"))
        #expect(inspector.androidStarts.isEmpty)
        inspector.androidDevices = []
        #expect(await harness.call("android_relaunch_with_lantern", ["app_id": "a.b"]).text.contains("No Android device"))
    }

    @Test func aRefusalIsAToolErrorWithTheReason() async {
        inspector.androidDevices = [Self.emulator]

        let reply = await harness.call("android_relaunch_with_lantern", ["app_id": "dev.lantern.demo.nosdk.nondebuggable"])

        #expect(reply.isError && reply.text.contains("isn't debuggable"))
    }

    @Test func anAppThatDoesntConnectGetsANote() async {
        inspector.androidDevices = [Self.emulator]
        inspector.sessions = []

        let started = await harness.call("android_relaunch_with_lantern", ["app_id": "dev.lantern.demo"])

        #expect(started["session"] == .null)
        #expect(started["note"]?.string?.contains("list_sessions") == true)
    }

    // MARK: General tools, Android session

    @Test func sessionsSayHowTheAppIsReached() async {
        let listed = await harness.call("list_sessions")["sessions"]?.array.first
        #expect(listed?["transport"] == "adb")
        #expect(listed?["adb_serial"] == "emulator-5554")
        #expect(listed?["virtual_device_id"] == .null)
    }

    /// Long, Float and Set<String> keep their kinds both ways.
    @Test func defaultsCarryAndroidsValueKinds() async {
        let long = await harness.call("defaults_set", ["key": "visits", "value": ["type": "long", "value": 5_000_000_000]])
        #expect(long["value"] == ["type": "long", "value": 5_000_000_000])
        let float = await harness.call("defaults_set", ["key": "ratio", "value": ["type": "float", "value": 0.5]])
        #expect(float["value"] == ["type": "float", "value": 0.5])
        let set = await harness.call("defaults_set", ["key": "beans", "value": ["type": "stringSet", "value": ["arabica", "robusta"]]])
        #expect(set["value"] == ["type": "stringSet", "value": ["arabica", "robusta"]])
        #expect(session.defaults[nil]?.first { $0.key == "beans" }?.value == .stringSet(["arabica", "robusta"]))

        let mixed = await harness.call("defaults_set", ["key": "beans", "value": ["type": "stringSet", "value": ["arabica", 1]]])
        #expect(mixed.isError && mixed.text.contains("array of strings"))
    }

    /// Timber lines are the app's own logging, Logcat lines the system's.
    @Test func logOriginsGroupAndroidsSources() async {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        session.logEntries = [
            LogEntry(date: start, level: .info, subsystem: "dev.lantern.demo", category: "Menu", message: "opened the menu", origin: .logcat),
            LogEntry(date: start + 1, level: .debug, subsystem: "", category: "Cart", message: "added", origin: .timber),
            LogEntry(date: start + 2, level: .warning, subsystem: "", category: "System.err", message: "oops", origin: .standardOutput),
        ]

        let own = await harness.call("logs_query", ["origin": "lantern"])["entries"]?.array ?? []
        #expect(own.map { $0["message"] } == ["added"])
        let system = await harness.call("logs_query", ["origin": "system"])["entries"]?.array ?? []
        #expect(system.map { $0["origin"] } == ["system"])
    }

    @Test func pushesAreFCMMessagesAndSayWhereTheyWent() async {
        let sent = await harness.call("push_send", ["payload": ["notification": ["title": "Order ready"], "data": ["orderId": "51"]]])
        #expect(sent["delivered"] == true)
        #expect(sent["detail"] == "Handed to BrewMessagingService")

        session.lastPushStatus = PushStatus(
            authorization: .authorized, alertsEnabled: true, badgesEnabled: false, soundsEnabled: true,
            isRegisteredForRemoteNotifications: true,
            delivered: [DeliveredNotification(
                id: "lantern:1", date: start, title: "Order ready", subtitle: "", body: "", categoryIdentifier: "",
                threadIdentifier: "", userInfoJSON: nil, isRemote: false, channelID: "lantern_push"
            )],
            notificationPermission: .granted
        )
        session.state = .disconnected(reason: nil)
        let status = await harness.call("push_status", ["session_id": .string(session.id.uuidString)])
        #expect(status["notification_permission"] == "granted")
        #expect(status["delivered"]?.array.first?["channel_id"] == "lantern_push")
    }

    private var start: Date { Date(timeIntervalSince1970: 1_700_000_000) }
}
