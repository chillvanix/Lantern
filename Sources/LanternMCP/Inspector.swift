//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

// The seam between the MCP tools and a Lantern host. The tools only translate arguments and
// results; everything they read or do goes through these protocols, which the host's own
// model implements (on the Mac: `Workspace` and `Session`, the same objects the window uses).
// Tests implement them with an in-memory fake.

/// Everything Lantern knows that isn't tied to one session.
@MainActor
public protocol LanternInspector: AnyObject, Sendable {
    /// Every session, newest first: connected apps, and recent ones kept after they disconnected.
    var inspectedSessions: [any InspectedSession] { get }

    /// An app's response mock rules, in the order they're tried.
    func mockRules(forApp appID: String) -> [MockRule]
    /// Validates and saves rules: each is added, or replaces the rule with the same id in
    /// place. All or nothing: if one is invalid, none is saved. Returns the rules as stored
    /// (normalised the way the editor does), in the order given.
    func saveMockRules(_ rules: [MockRule], forApp appID: String) throws -> [MockRule]
    func deleteMockRules(_ ids: Set<UUID>, forApp appID: String)

    /// Running Simulators and the apps installed on them.
    func virtualDevices() async throws -> [VirtualDevice]
    /// Quits the app on a Simulator and launches it again with Lantern inside. Returns its
    /// new session once it connects, or `nil` if it hasn't within a few seconds.
    func relaunchWithLantern(appID: String, deviceID: String) async throws -> (any InspectedSession)?

    /// Android devices and emulators adb reaches, with the apps the user installed on each.
    func androidDevices() async throws -> [AndroidDevice]
    /// Starts Lantern's agent in an Android app built without the SDK: restarts the app with it,
    /// or attaches it to the running process. Returns the app's new session once it connects,
    /// or `nil` if it hasn't within a few seconds. Throws the reason when the agent can't run
    /// in the app (not debuggable, Android too old).
    func startLantern(inAndroidApp packageName: String, serial: String, attaching: Bool) async throws -> (any InspectedSession)?
}

/// One running (or recently running) app.
@MainActor
public protocol InspectedSession: AnyObject {
    var id: UUID { get }
    /// `nil` until the app's hello arrives.
    var info: AppInfo? { get }
    var state: InspectedSessionState { get }
    var connectedSince: Date? { get }
    /// How the host reaches the app: `local` (Simulator or this computer), `usb`, `adb`, `demo`.
    var transport: String { get }
    /// The adb serial of the Android device or emulator the app runs on; `nil` for other apps.
    var adbSerial: String? { get }
    var isDemo: Bool { get }

    /// Recorded requests, oldest first.
    var transactions: [HTTPTransaction] { get }
    /// Recorded log entries, oldest first.
    var logEntries: [LogEntry] { get }
    /// The last notification state the app reported.
    var lastPushStatus: PushStatus? { get }
    /// Whether pushes can be delivered to this app: Simulator apps (through `simctl push`)
    /// and Android apps (which deliver a push themselves, `push.deliver`).
    var canSendPush: Bool { get }

    func fetchDefaults(suite: String?) async throws -> DefaultsSnapshot
    func writeDefault(_ key: String, to value: PlistValue, suite: String?) async throws -> DefaultsSnapshot
    /// Returns whether the key was set.
    func deleteDefault(_ key: String, suite: String?) async throws -> Bool

    func clearNetworkHistory() async throws
    func clearLogHistory() async throws

    func listDirectory(_ path: String) async throws -> DirectoryListing
    func readFile(_ path: String) async throws -> FileContents
    func removeFile(_ path: String) async throws

    func fetchPushStatus() async throws -> PushStatus
    /// Validates and delivers a push payload (JSON text) in the app's platform format: APNs
    /// for Apple apps, an FCM message for Android apps. Returns what the app did with it when
    /// it says ("Handed to BrewMessagingService"); throws with the reason if it wasn't delivered.
    func deliverPush(_ payload: String) async throws -> String?
    func clearDeliveredNotificationsAndWait() async throws -> PushStatus
}

public enum InspectedSessionState: Sendable, Hashable {
    case connecting
    case connected
    case disconnected(reason: String?)

    public var isDisconnected: Bool {
        if case .disconnected = self { true } else { false }
    }
}

/// A booted Simulator.
public struct VirtualDevice: Sendable, Hashable {
    public var id: String
    public var name: String
    /// "iOS 26.1", "Android 16".
    public var system: String
    public var apps: [App]

    public init(id: String, name: String, system: String, apps: [App]) {
        self.id = id
        self.name = name
        self.system = system
        self.apps = apps
    }

    public struct App: Sendable, Hashable {
        /// Bundle id.
        public var id: String
        public var name: String

        public init(id: String, name: String) {
            self.id = id
            self.name = name
        }
    }
}

/// An Android device or emulator, and the apps the user installed on it.
public struct AndroidDevice: Sendable, Hashable {
    /// adb's serial, e.g. `emulator-5554`.
    public var serial: String
    public var name: String
    /// "Android 16 (API 36)"; `nil` when the device didn't say.
    public var system: String?
    public var isEmulator: Bool
    public var apps: [App]

    public init(serial: String, name: String, system: String?, isEmulator: Bool, apps: [App]) {
        self.serial = serial
        self.name = name
        self.system = system
        self.isEmulator = isEmulator
        self.apps = apps
    }

    public struct App: Sendable, Hashable {
        public var packageName: String
        /// Lantern's agent runs only in debuggable builds.
        public var isDebuggable: Bool
        public var isRunning: Bool

        public init(packageName: String, isDebuggable: Bool, isRunning: Bool) {
            self.packageName = packageName
            self.isDebuggable = isDebuggable
            self.isRunning = isRunning
        }
    }
}
