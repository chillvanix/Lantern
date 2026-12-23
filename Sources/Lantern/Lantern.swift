//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import os

/// Lantern lets the Lantern Mac app look inside your running app: user defaults,
/// network traffic, logs and the sandbox file system.
///
/// ```swift
/// #if DEBUG
/// import Lantern
/// #endif
///
/// @main struct MyApp: App {
///     init() {
///         #if DEBUG
///         Lantern.start()
///         #endif
///     }
/// }
/// ```
///
/// The app listens on loopback only: the Mac reaches it in a Simulator or over USB,
/// nothing on the network can, and no Info.plist keys or permission prompts are needed.
public enum Lantern {
    public enum Feature: String, CaseIterable, Sendable {
        case defaults, network, logs, files, database, push
    }

    public struct Configuration: Sendable {
        /// Which inspectors to enable.
        public var features: Set<Feature>
        /// Also capture `os.Logger` / `OSLog` output of this process.
        public var capturesSystemLog: Bool
        /// Include `com.apple.*` subsystems in captured system logs (noisy).
        public var includesAppleSubsystems: Bool
        /// Record every `URLSession`, not only `URLSession.shared`, by instrumenting each
        /// session the app creates (`URLSession(configuration:…)`, Alamofire, Moya…).
        /// Needed for response mocks to reach those sessions. Background sessions are left alone.
        ///
        /// - Important: intercepted requests are performed by Lantern's own session, so the
        ///   original session's delegate never sees authentication challenges. **Certificate
        ///   pinning implemented in a session delegate is bypassed** for every session this
        ///   reaches, third-party SDKs included. Off by default.
        public var interceptsAllSessions: Bool
        /// Request and response bodies above this size are truncated.
        public var maximumBodySize: Int
        /// Header values replaced with a placeholder before leaving the device
        /// (case-insensitive). Set to `[]` to see them.
        public var redactedHeaders: Set<String>
        /// Lantern refuses to start in builds compiled without `DEBUG`, and in TestFlight,
        /// Ad Hoc and Enterprise builds, unless this is set (e.g. in a staging target).
        /// It never starts in App Store builds, whatever this says.
        public var allowsReleaseBuilds: Bool
        /// Start even inside a unit-test host (off by default, so test runs don't open ports).
        public var runsInTests: Bool
        /// Mirror `print()` and anything else written to stdout/stderr (swift-log's default
        /// handler, Kermit in KMP apps) into the Lantern console. Output still reaches Xcode.
        public var capturesStandardOutput: Bool
        /// App Group identifiers whose defaults suites and shared containers to expose.
        /// Groups in the app's entitlements are found automatically where possible
        /// (Simulator builds, development-signed device builds).
        public var appGroups: [String]

        public init(
            features: Set<Feature> = Set(Feature.allCases),
            capturesSystemLog: Bool = true,
            includesAppleSubsystems: Bool = false,
            interceptsAllSessions: Bool = false,
            maximumBodySize: Int = 1024 * 1024,
            redactedHeaders: Set<String> = ["Authorization", "Proxy-Authorization", "Cookie", "Set-Cookie", "X-API-Key"],
            allowsReleaseBuilds: Bool = false,
            runsInTests: Bool = false,
            capturesStandardOutput: Bool = true,
            appGroups: [String] = []
        ) {
            self.features = features
            self.capturesSystemLog = capturesSystemLog
            self.includesAppleSubsystems = includesAppleSubsystems
            self.interceptsAllSessions = interceptsAllSessions
            self.maximumBodySize = maximumBodySize
            self.redactedHeaders = redactedHeaders
            self.allowsReleaseBuilds = allowsReleaseBuilds
            self.runsInTests = runsInTests
            self.capturesStandardOutput = capturesStandardOutput
            self.appGroups = appGroups
        }
    }

    static let runtime = LanternRuntime()

    private enum Command: Sendable {
        case start(Configuration, DeviceDescription?)
        case stop
    }

    /// Start/stop requests run strictly in call order, one at a time.
    private static let commands: AsyncStream<Command>.Continuation = {
        let (stream, continuation) = AsyncStream.makeStream(of: Command.self)
        Task {
            for await command in stream {
                switch command {
                case .start(let configuration, let device): await runtime.start(configuration, device: device)
                case .stop: await runtime.stop()
                }
            }
        }
        return continuation
    }()

    /// Starts listening for Lantern hosts. Safe to call more than once.
    public static func start(_ configuration: Configuration = .init()) {
        guard BuildGuard.allowsStart(configuration) else { return }
        // Network interception must be in place before the app's first request,
        // so it is installed synchronously rather than inside the runtime's task.
        if configuration.features.contains(.network) {
            NetworkInterceptor.install(
                allSessions: configuration.interceptsAllSessions,
                maximumBodySize: configuration.maximumBodySize,
                redactedHeaders: configuration.redactedHeaders
            )
        }
        if configuration.features.contains(.logs) { LogBuffer.setRecording(true) }
        // Same for stdout: anything printed right after `start()` must already be captured.
        if configuration.features.contains(.logs), configuration.capturesStandardOutput {
            StandardOutputCapture.start(into: LogBuffer.shared)
        }
        // Apps call this on the main thread, where reading the device (`UIDevice`) takes
        // microseconds. Read later from the runtime, it would wait for the main thread to finish
        // launching the app, and Lantern couldn't connect (or send mock rules) until then.
        // On macOS the runtime reads it off the main thread anyway.
        #if canImport(UIKit)
        let device = Thread.isMainThread ? MainActor.assumeIsolated { DeviceDescription.current } : nil
        #else
        let device: DeviceDescription? = nil
        #endif
        commands.yield(.start(configuration, device))
    }

    /// Stops listening and disconnects all hosts.
    public static func stop() {
        NetworkInterceptor.disable()
        // Synchronously, mirroring `start()`: a queued runtime stop must not tear down the
        // capture of a `start()` that follows right after.
        StandardOutputCapture.stop()
        LogBuffer.setRecording(false)
        commands.yield(.stop)
    }

    /// Adds Lantern's request capture to a configuration you build yourself.
    /// The pinning caveat of ``Configuration/interceptsAllSessions`` applies.
    public static func instrument(_ configuration: URLSessionConfiguration) {
        NetworkInterceptor.instrument(configuration)
    }

    /// Writes a message to the Lantern console (and to the unified log, so it also
    /// shows up in Xcode). While Lantern isn't running, only to the unified log.
    public static func log(
        _ message: @autoclosure () -> String,
        level: LogLevel = .info,
        category: String = "App",
        fileID: String = #fileID,
        line: Int = #line
    ) {
        let text = message()
        if LogBuffer.isRecording {
            let file = fileID.split(separator: "/").last.map(String.init) ?? fileID
            LogBuffer.shared.append(LogEntry(
                level: level,
                subsystem: Bundle.main.bundleIdentifier ?? "app",
                category: category,
                message: text,
                origin: .lantern,
                location: "\(file):\(line)"
            ))
        }
        Logger(subsystem: LogBuffer.ownSubsystem, category: category)
            .log(level: level.osLogType, "\(text, privacy: .public)")
    }
}

/// Keeps Lantern out of builds that reach users.
enum BuildGuard {
    enum Distribution: Equatable {
        /// Simulator, or a device build installed from Xcode.
        case development
        /// Ad Hoc or Enterprise: has a provisioning profile but isn't a debug build.
        case provisioned
        case testFlight
        case appStore
    }

    enum Decision: Equatable {
        case start
        case refuse(String)
    }

    static func allowsStart(_ configuration: Lantern.Configuration) -> Bool {
        let environment = ProcessInfo.processInfo.environment
        // SwiftUI previews run the app's `init` in a helper process on the Mac — it would
        // open ports and show up in the sidebar as a phantom app.
        if environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return false }
        if !configuration.runsInTests, environment["XCTestConfigurationFilePath"] != nil || environment["XCTestSessionIdentifier"] != nil {
            return false
        }
        #if DEBUG
        let isDebugBuild = true
        #else
        let isDebugBuild = false
        #endif
        switch decide(distribution: distribution, isDebugBuild: isDebugBuild, allowsReleaseBuilds: configuration.allowsReleaseBuilds) {
        case .start:
            return true
        case .refuse(let reason):
            Log.runtime.fault("Lantern refused to start: \(reason, privacy: .public)")
            return false
        }
    }

    /// The policy, separate from the environment so it can be tested.
    static func decide(distribution: Distribution, isDebugBuild: Bool, allowsReleaseBuilds: Bool) -> Decision {
        switch distribution {
        case .appStore:
            // Never, whatever the configuration says: this is what real users run.
            return .refuse("App Store build.")
        case .testFlight, .provisioned:
            // Typically a staging target; opt in explicitly.
            return allowsReleaseBuilds ? .start : .refuse("\(distribution) build. Set allowsReleaseBuilds to enable it.")
        case .development:
            return isDebugBuild || allowsReleaseBuilds ? .start : .refuse("Release build. Set allowsReleaseBuilds to enable it.")
        }
    }

    /// Read from where the system puts the App Store receipt, rather than through the
    /// deprecated `appStoreReceiptURL` (its replacement, `AppTransaction`, is async, and this
    /// decision has to be made synchronously before anything starts).
    static var distribution: Distribution {
        #if targetEnvironment(simulator)
        return .development
        #elseif os(macOS) || targetEnvironment(macCatalyst)
        // Mac App Store apps carry `Contents/_MASReceipt/receipt`.
        let receipt = Bundle.main.bundleURL.appending(path: "Contents/_MASReceipt/receipt")
        return FileManager.default.fileExists(atPath: receipt.path) ? .appStore : .development
        #else
        // App Store and TestFlight builds carry no provisioning profile; the receipt next to
        // the bundle tells them apart (`StoreKit/sandboxReceipt` is TestFlight's).
        guard Bundle.main.path(forResource: "embedded", ofType: "mobileprovision") == nil else {
            return isDebuggable ? .development : .provisioned
        }
        let storeKit = Bundle.main.bundleURL.deletingLastPathComponent().appending(path: "StoreKit")
        let isTestFlight = FileManager.default.fileExists(atPath: storeKit.appending(path: "sandboxReceipt").path)
        return isTestFlight ? .testFlight : .appStore
        #endif
    }

    #if !os(macOS) && !targetEnvironment(macCatalyst) && !targetEnvironment(simulator)
    /// Development-signed builds carry `get-task-allow`, which lets Xcode attach a debugger.
    private static var isDebuggable: Bool {
        guard let path = Bundle.main.path(forResource: "embedded", ofType: "mobileprovision"),
              let data = FileManager.default.contents(atPath: path),
              let text = String(data: data, encoding: .isoLatin1),
              let start = text.range(of: "<plist"), let end = text.range(of: "</plist>"),
              let plist = try? PropertyListSerialization.propertyList(
                  from: Data(text[start.lowerBound..<end.upperBound].utf8), format: nil
              ) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any]
        else { return false }
        return entitlements["get-task-allow"] as? Bool ?? false
    }
    #endif
}

extension LogLevel {
    var osLogType: OSLogType {
        switch self {
        case .debug: .debug
        case .info: .info
        case .notice: .default
        case .warning, .error: .error
        case .fault: .fault
        }
    }
}
