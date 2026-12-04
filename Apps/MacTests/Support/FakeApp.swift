//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Network

/// A Lantern app on a loopback port, as far as the host can tell. It speaks the real wire
/// protocol through LanternKit's listener, so the workspace's connections, links and
/// sessions run exactly as with a real app.
final class FakeApp: Sendable {
    enum Behavior: Sendable {
        /// Answers the host's hello with its own and a defaults snapshot.
        case answers
        /// Accepts each connection and closes it without a word: a host can't tell this from
        /// an app that stays silent until the hello times out, only it doesn't take 5 s.
        case silent
    }

    static let defaults = [DefaultsEntry(key: "brew.strength", value: .integer(3))]

    let info: AppInfo
    let route: AppRoute
    private let listener: WireListener
    private let serving: Task<Void, Never>

    init(_ behavior: Behavior, info: AppInfo = .fixture()) async throws {
        let listener = try WireListener(port: .any)
        let port = try await listener.start()
        self.info = info
        self.listener = listener
        route = .loopback(port: port.rawValue)
        serving = Task {
            await withDiscardingTaskGroup { group in
                for await connection in listener.connections {
                    group.addTask { await Self.serve(connection, behavior: behavior, info: info) }
                }
            }
        }
    }

    func stop() async {
        await listener.stop()
        serving.cancel()
    }

    private static func serve(_ connection: WireConnection, behavior: Behavior, info: AppInfo) async {
        await connection.start()
        for await event in connection.events {
            switch (event, behavior) {
            case (.ready, .silent):
                await connection.cancel()
            case (.message(let envelope), .answers) where envelope.plugin == .app:
                try? await connection.send(Envelope(AppChannel.self, device: .hello(info)))
                let snapshot = DefaultsSnapshot(suite: nil, entries: Self.defaults, availableSuites: [])
                try? await connection.send(Envelope(DefaultsChannel.self, device: .snapshot(snapshot)))
            default:
                break
            }
        }
    }
}

/// A discovery source that reports whatever routes the test says are listening, and keeps
/// a log of what the workspace asked of it, in order.
actor FakeSource: DiscoverySource {
    nonisolated let kind: DiscoverySourceKind
    private var listening: Set<AppRoute> = []
    private var devices: [String] = []
    /// "connect <route>" once a connection is handed out, "release" for ``releaseAll()``.
    private(set) var log: [String] = []
    private(set) var connectionRequests = 0
    /// While set, ``connection(to:)`` waits for ``letConnectionsThrough()``.
    private var isHoldingConnections = false
    private var held: [CheckedContinuation<Void, Never>] = []
    private var heldWaiters: [CheckedContinuation<Void, Never>] = []

    init(kind: DiscoverySourceKind = .loopback) {
        self.kind = kind
    }

    func setListening(_ routes: Set<AppRoute>, devices: [String] = []) {
        listening = routes
        self.devices = devices
    }

    func holdConnections() {
        isHoldingConnections = true
    }

    /// Returns once a connection is waiting to be let through.
    func untilAConnectionIsHeld() async {
        guard held.isEmpty else { return }
        await withCheckedContinuation { heldWaiters.append($0) }
    }

    func letConnectionsThrough() {
        isHoldingConnections = false
        held.forEach { $0.resume() }
        held = []
    }

    // MARK: - DiscoverySource

    func scan(skipping linked: Set<AppRoute>) async -> DiscoveryReport {
        DiscoveryReport(listening: listening, devices: devices)
    }

    func connection(to route: AppRoute) async throws -> WireConnection {
        connectionRequests += 1
        if isHoldingConnections {
            await withCheckedContinuation { continuation in
                held.append(continuation)
                heldWaiters.forEach { $0.resume() }
                heldWaiters = []
            }
        }
        guard case .loopback(let port) = route, let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw DiscoveryError.foreignRoute(route)
        }
        log.append("connect \(port)")
        return WireConnection(to: .hostPort(host: .ipv4(.loopback), port: nwPort))
    }

    func releaseAll() async {
        log.append("release")
    }
}
