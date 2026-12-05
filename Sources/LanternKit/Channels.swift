//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

public extension PluginID {
    static let app: PluginID = "app"
    static let defaults: PluginID = "defaults"
    static let network: PluginID = "network"
    static let logs: PluginID = "logs"
    static let files: PluginID = "files"
    static let push: PluginID = "push"
}

// MARK: - App

/// Handshake. The host speaks first:
///
///     host → app   hello(hostName, protocolVersion)
///     app  → host  hello(AppInfo) + history          when the versions match
///     app  → host  incompatible(…), then closes      when they don't
///
/// Until the host's hello arrives the app sends nothing and ignores every other message,
/// so port probes and stray local processes never see any data.
///
/// These messages are how two versions find out they disagree, so their shape never
/// changes: fields may be added (optional), never removed or retyped.
public enum AppChannel: Channel {
    public static let id = PluginID.app

    public enum HostMessage: Codable, Sendable {
        case hello(hostName: String, protocolVersion: Int)
    }

    public enum DeviceMessage: Codable, Sendable {
        case hello(AppInfo)
        case incompatible(Incompatibility)
    }
}

public enum Handshake {
    /// How long an app waits for the host's hello before dropping the connection.
    public static let timeout: Duration = .seconds(3)

    /// Versions must match exactly while the protocol is pre-1.0.
    public static func isCompatible(host: Int, app: Int) -> Bool { host == app }
}

/// What an app tells a host it can't talk to — enough to say which side to update.
public struct Incompatibility: Codable, Sendable, Hashable {
    public var appName: String
    public var bundleID: String
    public var sdkVersion: String
    public var appProtocolVersion: Int
    public var hostProtocolVersion: Int

    public init(appName: String, bundleID: String, sdkVersion: String, appProtocolVersion: Int, hostProtocolVersion: Int) {
        self.appName = appName
        self.bundleID = bundleID
        self.sdkVersion = sdkVersion
        self.appProtocolVersion = appProtocolVersion
        self.hostProtocolVersion = hostProtocolVersion
    }

    /// Which side is behind, in words for the UI.
    public var advice: String {
        appProtocolVersion < hostProtocolVersion
            ? "The app uses an older Lantern SDK (\(sdkVersion)). Update the package in the app."
            : "The app uses a newer Lantern SDK (\(sdkVersion)). Update the Lantern Mac app."
    }
}

public struct AppInfo: Codable, Sendable, Hashable {
    public var sessionID: UUID
    public var appName: String
    public var bundleID: String
    public var appVersion: String
    public var buildNumber: String
    public var deviceName: String
    public var deviceModel: String
    public var systemName: String
    public var systemVersion: String
    public var isSimulator: Bool
    public var launchDate: Date
    public var sandboxPath: String
    public var sdkVersion: String
    public var protocolVersion: Int
    public var plugins: [PluginID]
    public var icon: Data?
    /// Set when running in a Simulator, so the host can address it with `simctl`.
    public var simulatorUDID: String?
    /// `Locale.current` / `TimeZone.current` identifiers — the usual suspects in date and currency bugs.
    public var locale: String?
    public var timeZone: String?
    /// Inserted into an app built without the SDK (the Mac app's "Relaunch with Lantern").
    public var isInjected: Bool?
    /// See ``AppCapability``. `nil` from SDKs before 0.5.
    public var capabilities: [String]?
    /// The operating system the app runs on. Every protocol 3 app sends it; it is optional
    /// so that a host can still read an older app's hello far enough to say it's too old.
    public var platform: Platform?

    public init(
        sessionID: UUID, appName: String, bundleID: String, appVersion: String, buildNumber: String,
        deviceName: String, deviceModel: String, systemName: String, systemVersion: String,
        isSimulator: Bool, launchDate: Date, sandboxPath: String, sdkVersion: String,
        protocolVersion: Int, plugins: [PluginID], icon: Data?, simulatorUDID: String? = nil,
        locale: String? = nil, timeZone: String? = nil, isInjected: Bool? = nil, capabilities: [String]? = nil,
        platform: Platform? = nil
    ) {
        self.sessionID = sessionID
        self.appName = appName
        self.bundleID = bundleID
        self.appVersion = appVersion
        self.buildNumber = buildNumber
        self.deviceName = deviceName
        self.deviceModel = deviceModel
        self.systemName = systemName
        self.systemVersion = systemVersion
        self.isSimulator = isSimulator
        self.launchDate = launchDate
        self.sandboxPath = sandboxPath
        self.sdkVersion = sdkVersion
        self.protocolVersion = protocolVersion
        self.plugins = plugins
        self.icon = icon
        self.simulatorUDID = simulatorUDID
        self.locale = locale
        self.timeZone = timeZone
        self.isInjected = isInjected
        self.capabilities = capabilities
        self.platform = platform
    }
}

/// The operating system an app runs on. A string on the wire and open-ended like
/// ``PluginID``: a host meeting a platform it doesn't know still shows the app.
public struct Platform: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    /// iPhone and iPad apps, including iPad apps running on a Mac with Apple silicon.
    public static let iOS: Platform = "ios"
    /// Mac apps, Mac Catalyst apps among them.
    public static let macOS: Platform = "macos"
    public static let tvOS: Platform = "tvos"
    public static let visionOS: Platform = "visionos"
    public static let android: Platform = "android"

    /// What a host calls a virtual device of this platform.
    public var virtualDeviceName: String { self == .android ? "Emulator" : "Simulator" }
}

/// Things an app can do beyond the plugins it lists, for hosts to check before offering them.
public enum AppCapability {
    /// Understands `NetworkChannel.HostMessage.setMocks`.
    public static let responseMocks = "network.mocks"
    /// Delivers a push itself on `PushChannel.HostMessage.deliver` (Android, where the
    /// host has nothing like `simctl push`).
    public static let pushDelivery = "push.deliver"
}

// MARK: - User Defaults

/// An app's key-value preferences. A *suite* is one store of them:
///
/// - Apple: `nil` is `UserDefaults.standard`; a name is a `UserDefaults(suiteName:)`
///   suite, an App Group's among them.
/// - Android: `nil` is the default `SharedPreferences` file (`<package>_preferences`); a
///   name is another `shared_prefs/<name>.xml` file, and `datastore/<name>` is the Jetpack
///   DataStore file `datastore/<name>.preferences_pb`. The `/` can't clash with a
///   `SharedPreferences` name, which Android forbids to contain one.
public enum DefaultsChannel: Channel {
    public static let id = PluginID.defaults

    public enum HostMessage: Codable, Sendable {
        case fetch(suite: String?)
        case set(key: String, value: PlistValue, suite: String?)
        case remove(key: String, suite: String?)
    }

    public enum DeviceMessage: Codable, Sendable {
        case snapshot(DefaultsSnapshot)
        /// A `set` or `remove` the app couldn't carry out, e.g. a value of a kind the store
        /// can't hold or a DataStore write that failed. Apple's `UserDefaults` never fails.
        case failure(key: String, suite: String?, message: String)
    }
}

public struct DefaultsSnapshot: Codable, Sendable, Hashable {
    public var suite: String?
    public var entries: [DefaultsEntry]
    /// Suites found in `Library/Preferences`, so the host can offer a picker.
    public var availableSuites: [String]

    public init(suite: String?, entries: [DefaultsEntry], availableSuites: [String]) {
        self.suite = suite
        self.entries = entries
        self.availableSuites = availableSuites
    }
}

public struct DefaultsEntry: Codable, Sendable, Hashable, Identifiable {
    public var key: String
    public var value: PlistValue
    public var id: String { key }

    public init(key: String, value: PlistValue) {
        self.key = key
        self.value = value
    }
}

// MARK: - Network

public enum NetworkChannel: Channel {
    public static let id = PluginID.network

    public enum HostMessage: Codable, Sendable {
        case clear
        /// Replaces this host's mock rules. Sent on connect and whenever the host's rules
        /// change; the app drops them when that host disconnects. Older SDKs ignore it (they
        /// don't list ``AppCapability/responseMocks``).
        case setMocks([MockRule])
    }

    public enum DeviceMessage: Codable, Sendable {
        /// Everything recorded so far; sent when a host connects.
        case history([HTTPTransaction])
        /// New or changed transactions. Hosts upsert by `id`.
        case update([HTTPTransaction])
        case cleared
    }
}

public struct HTTPTransaction: Codable, Sendable, Hashable, Identifiable {
    public enum State: String, Codable, Sendable { case pending, completed, failed }

    public var id: UUID
    public var startDate: Date
    public var url: String
    public var method: String
    public var requestHeaders: [HTTPHeader]
    public var requestBody: HTTPBody?
    public var state: State
    public var statusCode: Int?
    public var responseHeaders: [HTTPHeader]
    public var responseBody: HTTPBody?
    public var errorDescription: String?
    public var duration: TimeInterval?
    /// Set on a 3xx the app's URL loading system followed: where the next hop went (that
    /// hop is its own transaction). `nil` for a redirect the app refused, which ends here.
    /// Optional, so hosts and apps one patch version apart still decode each other.
    public var redirectedTo: String?
    /// The ``MockRule`` that answered this request instead of the network.
    public var mockRuleID: UUID?

    public init(
        id: UUID = UUID(), startDate: Date = .now, url: String, method: String,
        requestHeaders: [HTTPHeader] = [], requestBody: HTTPBody? = nil, state: State = .pending,
        statusCode: Int? = nil, responseHeaders: [HTTPHeader] = [], responseBody: HTTPBody? = nil,
        errorDescription: String? = nil, duration: TimeInterval? = nil, redirectedTo: String? = nil,
        mockRuleID: UUID? = nil
    ) {
        self.id = id
        self.startDate = startDate
        self.url = url
        self.method = method
        self.requestHeaders = requestHeaders
        self.requestBody = requestBody
        self.state = state
        self.statusCode = statusCode
        self.responseHeaders = responseHeaders
        self.responseBody = responseBody
        self.errorDescription = errorDescription
        self.duration = duration
        self.redirectedTo = redirectedTo
        self.mockRuleID = mockRuleID
    }
}

public struct HTTPHeader: Codable, Sendable, Hashable {
    public var name: String
    public var value: String

    /// What the SDK records in place of a redacted header's value.
    public static let redactedValue = "<redacted by Lantern>"

    public init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

public struct HTTPBody: Codable, Sendable, Hashable {
    public var data: Data
    /// Size before truncation.
    public var totalSize: Int
    public var contentType: String?

    public var isTruncated: Bool { data.count < totalSize }

    public init(data: Data, totalSize: Int, contentType: String?) {
        self.data = data
        self.totalSize = totalSize
        self.contentType = contentType
    }
}

public extension [HTTPHeader] {
    subscript(name name: String) -> String? {
        first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }
}

// MARK: - Logs

public enum LogsChannel: Channel {
    public static let id = PluginID.logs

    public enum HostMessage: Codable, Sendable {
        case clear
    }

    public enum DeviceMessage: Codable, Sendable {
        case history([LogEntry])
        case append([LogEntry])
        case cleared
    }
}

public enum LogLevel: Int, Codable, Sendable, CaseIterable, Comparable {
    case debug, info, notice, warning, error, fault

    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    public var title: String {
        switch self {
        case .debug: "Debug"
        case .info: "Info"
        case .notice: "Notice"
        case .warning: "Warning"
        case .error: "Error"
        case .fault: "Fault"
        }
    }
}

public struct LogEntry: Codable, Sendable, Hashable, Identifiable {
    /// Where the SDK picked the entry up, which is not always where it was written: a
    /// line is captured once, by the first of these that sees it.
    public enum Origin: String, Codable, Sendable {
        /// `Lantern.log(...)`
        case lantern
        /// Captured from the unified logging system (`os.Logger`, `NSLog`).
        case osLog
        /// Written to stdout/stderr: `print()`, swift-log's default handler, Kermit;
        /// on Android, `System.out` / `System.err`.
        case standardOutput
        /// Read from Android's Logcat for the app's own process: `android.util.Log`,
        /// native `__android_log_print`, and libraries that log through either.
        case logcat
        /// Handed to the SDK's `Timber.Tree`. Such a line is not read from Logcat again.
        case timber
    }

    public var id: UUID
    public var date: Date
    public var level: LogLevel
    public var subsystem: String
    public var category: String
    public var message: String
    public var origin: Origin
    /// `File.swift:42` for `Lantern.log` calls.
    public var location: String?

    public init(
        id: UUID = UUID(), date: Date = .now, level: LogLevel, subsystem: String, category: String,
        message: String, origin: Origin, location: String? = nil
    ) {
        self.id = id
        self.date = date
        self.level = level
        self.subsystem = subsystem
        self.category = category
        self.message = message
        self.origin = origin
        self.location = location
    }
}

// MARK: - Files

public enum FilesChannel: Channel {
    public static let id = PluginID.files

    /// Paths are relative to the app's sandbox root; `""` is the root itself. Other roots
    /// appear as folders named `@<root>` at the top: an App Group's container
    /// (`@group.com.example`) on Apple platforms; on Android, where the sandbox is
    /// `dataDir`, the app-specific external storage (`@external`, `@media`) and
    /// device-protected storage (`@device-protected`).
    public enum HostMessage: Codable, Sendable {
        case list(path: String)
        /// The first 8 MB, for previews.
        case read(path: String)
        /// One piece of a full download, for files of any size.
        case readChunk(path: String, offset: Int64)
        case delete(path: String)
    }

    public enum DeviceMessage: Codable, Sendable {
        case listing(DirectoryListing)
        case contents(FileContents)
        case chunk(FileChunk)
        case failure(path: String, message: String)
    }
}

public struct DirectoryListing: Codable, Sendable, Hashable {
    public var path: String
    public var items: [FileItem]

    public init(path: String, items: [FileItem]) {
        self.path = path
        self.items = items
    }
}

public struct FileItem: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var path: String
    public var isDirectory: Bool
    public var size: Int64
    public var modified: Date?
    /// Number of entries, for directories.
    public var childCount: Int?
    /// A symbolic link: listed as itself (deleting it removes the link, not its target).
    public var isSymbolicLink: Bool?
    public var id: String { path }

    public init(
        name: String, path: String, isDirectory: Bool, size: Int64, modified: Date?, childCount: Int?, isSymbolicLink: Bool? = nil
    ) {
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modified = modified
        self.childCount = childCount
        self.isSymbolicLink = isSymbolicLink
    }
}

public struct FileContents: Codable, Sendable, Hashable {
    public var path: String
    public var data: Data
    public var totalSize: Int64

    public var isTruncated: Bool { Int64(data.count) < totalSize }

    public init(path: String, data: Data, totalSize: Int64) {
        self.path = path
        self.data = data
        self.totalSize = totalSize
    }
}

public struct FileChunk: Codable, Sendable, Hashable {
    public static let maximumSize = 4 * 1024 * 1024

    public var path: String
    public var offset: Int64
    public var data: Data
    public var totalSize: Int64

    public var isLast: Bool { offset + Int64(data.count) >= totalSize }

    public init(path: String, offset: Int64, data: Data, totalSize: Int64) {
        self.path = path
        self.offset = offset
        self.data = data
        self.totalSize = totalSize
    }
}
