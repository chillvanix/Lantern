//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternHost
import LanternKit

/// The Mac's transport to an Android app, end to end against a real device or emulator: adb
/// discovery, the forward, the handshake, every message the app sends on connect decoded
/// with the same channel types the window uses, and the forward removed afterwards. The
/// Mac app's model on top of this is tested by `LanternMacTests/AndroidSessionTests`.
///
/// Runs only when `LANTERN_ANDROID_SERIAL` names a device that runs a Lantern app in the
/// foreground (Android freezes apps in the background, and a frozen app never answers):
///
/// ```
/// cd android && ./gradlew :demo:installDebug && adb shell am start -n dev.lantern.demo/.MainActivity
/// LANTERN_ANDROID_SERIAL=emulator-5554 swift test --filter AndroidDeviceTests
/// ```
///
/// `LANTERN_ANDROID_PACKAGE` picks the app (default `dev.lantern.demo`, Brew).
@Suite("Android device", .serialized, .timeLimit(.minutes(1)), .enabled(if: TestDevice.serial != nil))
struct AndroidDeviceTests {
    /// How long the app has to say hello and send each plugin's first message.
    private static let answerTimeout: Duration = .seconds(15)

    private let source = AndroidSource(locator: { ADBLocator() })

    @Test func connectsAndReceivesTheAppAndEveryChannelItServes() async throws {
        let serial = try #require(TestDevice.serial)
        let route = try await findApp(on: serial)
        let connection = try await source.connection(to: route)
        guard case .hostPort(_, let port) = connection.endpoint else { throw DiscoveryError.routeGone(route) }
        let adb = ADB(executable: try #require(ADBLocator().locate()))
        #expect(try await adb.forwards().contains { $0.serial == serial && $0.localPort == port.rawValue })

        // Whatever happens next, the forward goes: a failed run must not leave one behind.
        let app: ConnectedApp
        do {
            app = try await handshake(over: connection)
        } catch {
            await close(connection)
            throw error
        }
        await close(connection)
        #expect(try await !adb.forwards().contains { $0.serial == serial && $0.localPort == port.rawValue })

        let info = app.info
        #expect(info.platform == .android)
        #expect(info.bundleID == TestDevice.package)
        #expect(info.systemName == "Android")
        #expect(info.systemVersion.contains("(API "))
        #expect(info.protocolVersion == LanternService.protocolVersion)
        try #require(!info.plugins.isEmpty, "The app serves no inspector at all")
        for plugin in info.plugins {
            let message = try #require(app.firstMessages[plugin], "\(plugin.rawValue) sent nothing")
            Self.checkFirstMessage(message, of: plugin, in: info)
        }
    }

    // MARK: - Steps

    private func findApp(on serial: String) async throws -> AppRoute {
        let report = await source.scan(skipping: [])
        let route = report.listening.first { route in
            route.socketName.flatMap(AndroidAppSocket.init(name:))?.packageName == TestDevice.package && route.serial == serial
        }
        return try #require(route, "\(TestDevice.package) isn't running with Lantern on \(serial); found \(report.listening)")
    }

    private func close(_ connection: WireConnection) async {
        await connection.cancel()
        await source.connectionDidClose(connection)
    }

    private struct ConnectedApp {
        let info: AppInfo
        /// Each plugin's first message, decoded with its channel's type.
        var firstMessages: [PluginID: any Sendable] = [:]
    }

    private enum HandshakeError: Error, CustomStringConvertible {
        case refused
        case silent(heard: [PluginID])

        var description: String {
            switch self {
            case .refused: "The app refused the handshake"
            case .silent(let heard): "No complete answer within the timeout (heard from \(heard.map(\.rawValue))); is the app in the foreground?"
            }
        }
    }

    /// Says hello like the Mac app's `Link`, then reads until every listed plugin has spoken.
    /// Gives up after ``answerTimeout`` by closing the connection, which ends the events.
    private func handshake(over connection: WireConnection) async throws -> ConnectedApp {
        let timeout = Task {
            try await Task.sleep(for: Self.answerTimeout)
            await connection.cancel()
        }
        defer { timeout.cancel() }
        await connection.start()

        var app: ConnectedApp?
        for await event in connection.events {
            switch event {
            case .ready:
                connection.post(try Envelope(AppChannel.self, host: .hello(hostName: "Lantern tests", protocolVersion: LanternService.protocolVersion)))
            case .message(let envelope) where envelope.plugin == .app:
                guard case .hello(let info) = try envelope.deviceMessage(of: AppChannel.self) else { throw HandshakeError.refused }
                app = ConnectedApp(info: info)
            case .message(let envelope):
                guard var current = app, current.firstMessages[envelope.plugin] == nil else { continue }
                current.firstMessages[envelope.plugin] = try Self.decode(envelope)
                app = current
            case .closed:
                break
            }
            if let app, Set(app.firstMessages.keys).isSuperset(of: app.info.plugins) { return app }
        }
        throw HandshakeError.silent(heard: app.map { Array($0.firstMessages.keys) } ?? [])
    }

    /// Decodes a device message with its channel's type, the way `Session` does.
    private static func decode(_ envelope: Envelope) throws -> any Sendable {
        switch envelope.plugin {
        case .defaults: try envelope.deviceMessage(of: DefaultsChannel.self)
        case .network: try envelope.deviceMessage(of: NetworkChannel.self)
        case .logs: try envelope.deviceMessage(of: LogsChannel.self)
        case .files: try envelope.deviceMessage(of: FilesChannel.self)
        case .push: try envelope.deviceMessage(of: PushChannel.self)
        default: envelope.plugin.rawValue
        }
    }

    /// What each plugin sends first when a host connects (docs/protocol.md §7), with what it
    /// must hold for an Android app.
    private static func checkFirstMessage(_ message: any Sendable, of plugin: PluginID, in info: AppInfo) {
        switch message {
        case DefaultsChannel.DeviceMessage.snapshot(let snapshot):
            #expect(snapshot.suite == nil, "The default preferences come first")
        case FilesChannel.DeviceMessage.listing(let listing):
            #expect(!listing.items.isEmpty, "An app's data directory is never empty (it has shared_prefs at least)")
            #expect(listing.items.allSatisfy { !$0.path.isEmpty })
        case NetworkChannel.DeviceMessage.history, LogsChannel.DeviceMessage.history:
            break // May be empty: decoding it is the check.
        case PushChannel.DeviceMessage.status(let status):
            #expect(info.capabilities?.contains(AppCapability.pushDelivery) == true, "\(status)")
        default:
            Issue.record("\(plugin.rawValue) began with \(message)")
        }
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
