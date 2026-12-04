//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternHost
import LanternKit

/// The Mac's side of an Android session, end to end against a real device or emulator: adb
/// discovery, the forward, the handshake, and every message the app sends on connect,
/// decoded with the same channel types the window uses.
///
/// Runs only when `LANTERN_ANDROID_SERIAL` names a device that runs a Lantern app, e.g.:
///
/// ```
/// cd android && ./gradlew :demo:installDebug && adb shell am start -n dev.lantern.demo/.MainActivity
/// LANTERN_ANDROID_SERIAL=emulator-5554 swift test --filter AndroidDeviceTests
/// ```
///
/// `LANTERN_ANDROID_PACKAGE` picks the app (default `dev.lantern.demo`, Brew).
@Suite("Android device", .serialized, .timeLimit(.minutes(1)), .enabled(if: TestDevice.serial != nil))
struct AndroidDeviceTests {

    /// What each plugin sends first when a host connects (docs/protocol.md §7).
    static let firstMessages: [PluginID: String] = [
        .defaults: "snapshot", .network: "history", .logs: "history", .files: "listing", .push: "status",
    ]

    private let source = AndroidSource(locator: { ADBLocator() })

    @Test func connectsAndReceivesTheAppAndEveryChannel() async throws {
        let serial = try #require(TestDevice.serial)
        let route = try await findApp(on: serial)
        let connection = try await source.connection(to: route)
        await connection.start()

        let session = try await handshake(over: connection)
        let info = session.info
        #expect(info.platform == .android)
        #expect(info.bundleID == TestDevice.package)
        #expect(info.systemName == "Android")
        #expect(info.systemVersion.contains("(API "))
        #expect(info.protocolVersion == LanternService.protocolVersion)
        // Every plugin the app lists greeted the host with its first message, and it decoded.
        for plugin in info.plugins {
            #expect(session.firstMessages[plugin] == Self.firstMessages[plugin], "\(plugin.rawValue)")
        }

        // Closing the connection removes the forward it used, and only that one.
        guard case .hostPort(_, let port) = connection.endpoint else { throw DiscoveryError.routeGone(route) }
        let adb = ADB(executable: try #require(ADBLocator().locate()))
        #expect(try await adb.forwards().contains { $0.serial == serial && $0.localPort == port.rawValue })
        await connection.cancel()
        await source.connectionDidClose(connection)
        #expect(try await !adb.forwards().contains { $0.serial == serial && $0.localPort == port.rawValue })
    }

    // MARK: - Steps

    private func findApp(on serial: String) async throws -> AppRoute {
        let report = await source.scan(skipping: [])
        let route = report.listening.first { route in
            route.socketName.flatMap(AndroidAppSocket.init(name:))?.packageName == TestDevice.package && route.serial == serial
        }
        return try #require(route, "\(TestDevice.package) isn't running with Lantern on \(serial); found \(report.listening)")
    }

    private struct ConnectedApp {
        let info: AppInfo
        /// The first message's case name, per plugin.
        var firstMessages: [PluginID: String] = [:]
    }

    /// Says hello like the Mac app's `Link`, then reads until every listed plugin has spoken.
    private func handshake(over connection: WireConnection) async throws -> ConnectedApp {
        var app: ConnectedApp?
        for await event in connection.events {
            switch event {
            case .ready:
                connection.post(try Envelope(AppChannel.self, host: .hello(hostName: "Lantern tests", protocolVersion: LanternService.protocolVersion)))
            case .message(let envelope) where envelope.plugin == .app:
                guard case .hello(let info) = try envelope.deviceMessage(of: AppChannel.self) else {
                    Issue.record("The app refused the handshake")
                    return try #require(app)
                }
                app = ConnectedApp(info: info)
            case .message(let envelope):
                guard var current = app, current.firstMessages[envelope.plugin] == nil else { continue }
                current.firstMessages[envelope.plugin] = try Self.caseName(of: envelope)
                app = current
            case .closed(let reason):
                Issue.record("Closed before every plugin spoke: \(reason ?? "no reason")")
            }
            if let app, Set(app.firstMessages.keys).isSuperset(of: app.info.plugins) { return app }
        }
        return try #require(app)
    }

    /// Decodes a device message with its channel's type, the way `Session` does, and names its case.
    private static func caseName(of envelope: Envelope) throws -> String {
        let message: Any = switch envelope.plugin {
        case .defaults: try envelope.deviceMessage(of: DefaultsChannel.self)
        case .network: try envelope.deviceMessage(of: NetworkChannel.self)
        case .logs: try envelope.deviceMessage(of: LogsChannel.self)
        case .files: try envelope.deviceMessage(of: FilesChannel.self)
        case .push: try envelope.deviceMessage(of: PushChannel.self)
        default: "unknown"
        }
        return String(describing: message).prefix { $0 != "(" }.description
    }
}

/// The device and app named by the environment.
private enum TestDevice {
    static let serial = ProcessInfo.processInfo.environment["LANTERN_ANDROID_SERIAL"]
    static let package = ProcessInfo.processInfo.environment["LANTERN_ANDROID_PACKAGE"] ?? "dev.lantern.demo"
}

private extension AppRoute {
    var serial: String? { if case .adb(let serial, _) = self { serial } else { nil } }
    var socketName: String? { if case .adb(_, let name) = self { name } else { nil } }
}
