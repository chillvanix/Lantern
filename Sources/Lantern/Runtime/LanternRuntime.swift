//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import Network
import os

typealias PeerID = UUID

/// A device-side inspector. Each plugin owns one ``Channel`` and talks to hosts through a ``Hub``.
protocol DevicePlugin: Sendable {
    var id: PluginID { get }
    func activate(_ hub: Hub) async
    /// A host finished the handshake; send it the current state.
    func peerDidConnect(_ peer: PeerID) async
    func receive(_ envelope: Envelope, from peer: PeerID) async
    /// A host that completed the handshake went away; `isLast` when none are left.
    func peerDidDisconnect(_ peer: PeerID, isLast: Bool) async
    func deactivate() async
}

extension DevicePlugin {
    func peerDidDisconnect(_ peer: PeerID, isLast: Bool) async {}
}

/// What a plugin is allowed to do with the runtime: send messages and ask whether anyone listens.
struct Hub: Sendable {
    let runtime: LanternRuntime

    func hasPeers() async -> Bool { await runtime.hasPeers }

    /// Sends to one peer, or to every connected peer when `peer` is `nil`.
    func send<C: Channel>(_ channel: C.Type, _ message: C.DeviceMessage, to peer: PeerID? = nil) async {
        // Nobody listening: skip the encoding work entirely.
        if peer == nil, await !runtime.hasPeers { return }
        do {
            await runtime.send(try Envelope(channel, device: message), to: peer)
        } catch {
            Log.runtime.error("Failed to encode \(C.id.rawValue, privacy: .public) message: \(error, privacy: .public)")
        }
    }
}

enum Log {
    static let runtime = Logger(subsystem: LogBuffer.ownSubsystem, category: "Runtime")
}

/// Owns the listener, the connected hosts and the plugins.
actor LanternRuntime {
    private var configuration = Lantern.Configuration()
    private var appInfo: AppInfo?
    private var plugins: [PluginID: any DevicePlugin] = [:]
    private var listener: WireListener?
    /// The loopback port the app listens on, once it does.
    private(set) var port: UInt16?
    private var listenerTask: Task<Void, Never>?
    /// Hosts that completed the handshake: the only ones that receive data.
    private var peers: [PeerID: WireConnection] = [:]
    /// Connected but not yet introduced (probes, hosts mid-handshake, strangers).
    private var pending: [PeerID: WireConnection] = [:]
    private var hostNames: [PeerID: String] = [:]
    /// Peers still receiving their history: live broadcasts for them wait here.
    private var syncing: [PeerID: [Envelope]] = [:]
    private var isRunning = false
    /// Hosts that said hello before the plugins were ready wait here.
    private var readyWaiters: [CheckedContinuation<Void, Never>]? = []
    /// The app icon for the hello, rendered off the main thread from the first connection on
    /// (a host's probe comes just before its hello), so launches Lantern never sees don't pay for it.
    private var iconTask: Task<Data?, Never>?
    /// Plugins in the order they send their initial state: the network first, so a host's mock
    /// rules (held until then, see `heldForInitialState`) apply as early as possible.
    private var pluginOrder: [PluginID] = []
    /// For a host still receiving its initial state: its messages to each plugin that hasn't sent
    /// its own yet. A plugin's replies then never come before its initial state.
    private var heldForInitialState: [PeerID: [PluginID: [Envelope]]] = [:]
    private let sessionID = UUID()

    /// `device` is read on the main thread by `Lantern.start()` when it can be; `nil` reads it here.
    func start(_ configuration: Lantern.Configuration, device: DeviceDescription?) async {
        guard !isRunning else { return }
        isRunning = true
        self.configuration = configuration
        readyWaiters = []

        let plugins = Self.makePlugins(for: configuration)
        self.plugins = Dictionary(plugins.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Listen first, so Lantern finds the app while the rest gets ready: the sooner it
        // connects, the sooner its mock rules apply. A host that says hello before then waits.
        listenerTask = Task { await self.serve() }
        pluginOrder = plugins.map(\.id).sorted { $0 == .network && $1 != .network }

        #if canImport(UIKit)
        let device = if let device { device } else { await DeviceDescription.current }
        #else
        let device = device ?? DeviceDescription.current
        #endif
        appInfo = AppInfoProvider.current(sessionID: sessionID, plugins: plugins.map(\.id), device: device)
        let hub = Hub(runtime: self)
        for plugin in plugins {
            await plugin.activate(hub)
        }
        markReady()
    }

    private func markReady() {
        let waiters = readyWaiters ?? []
        readyWaiters = nil
        waiters.forEach { $0.resume() }
    }

    private func untilReady() async {
        guard readyWaiters != nil else { return }
        await withCheckedContinuation { readyWaiters?.append($0) }
    }

    func stop() async {
        guard isRunning else { return }
        isRunning = false
        listenerTask?.cancel()
        listenerTask = nil
        await listener?.stop()
        listener = nil
        for peer in Array(peers.values) + Array(pending.values) {
            await peer.cancel()
        }
        peers.removeAll()
        pending.removeAll()
        for plugin in plugins.values {
            await plugin.deactivate()
        }
        plugins.removeAll()
        syncing.removeAll()
        heldForInitialState.removeAll()
        markReady() // A host waiting on a runtime that stopped finds no app info and gives up.
    }

    var hasPeers: Bool { !peers.isEmpty }

    /// Direct sends (to one peer) go out at once — that's how plugins deliver history.
    /// Broadcasts are held back for a peer that's still receiving its history, then flushed
    /// in order, so a live update can never be overwritten by an older history chunk.
    func send(_ envelope: Envelope, to peer: PeerID?) async {
        if let peer {
            try? await peers[peer]?.send(envelope)
            return
        }
        for (id, connection) in peers {
            if syncing[id] != nil {
                syncing[id]?.append(envelope)
            } else {
                try? await connection.send(envelope)
            }
        }
    }

    // MARK: - Listening

    /// Keeps the loopback listener up for as long as the runtime runs. iOS tears listeners
    /// down while the app is suspended; this loop (not recursion) brings them back.
    private func serve() async {
        while isRunning, !Task.isCancelled {
            if let listener = await bind() {
                // `stop()` may have run while we were binding; don't keep a listener it can't see.
                guard isRunning, !Task.isCancelled else {
                    await listener.stop()
                    return
                }
                self.listener = listener
                #if targetEnvironment(simulator) || os(macOS)
                // Lantern on this Mac connects now rather than at its next look for apps.
                Task.detached(priority: .userInitiated) { Doorbell.ring() }
                #endif
                for await connection in listener.connections {
                    await accept(connection)
                }
                self.listener = nil
            }
            guard isRunning else { return }
            try? await Task.sleep(for: .seconds(2))
        }
    }

    /// Takes the first free port; other apps (or other Simulators) may hold earlier ones.
    private func bind() async -> WireListener? {
        for port in LanternService.localPorts {
            guard let nwPort = NWEndpoint.Port(rawValue: port),
                  let listener = try? WireListener(port: nwPort) else { continue }
            if (try? await listener.start()) != nil {
                self.port = port
                Log.runtime.info("Listening on 127.0.0.1:\(port)")
                return listener
            }
        }
        Log.runtime.error("All Lantern loopback ports are taken")
        return nil
    }

    // MARK: - Peers

    private func accept(_ connection: WireConnection) async {
        if iconTask == nil {
            iconTask = Task.detached(priority: .userInitiated) { DeviceDescription.iconPNG }
        }
        pending[connection.id] = connection
        await connection.start()
        Task {
            for await event in connection.events {
                await self.handle(event, from: connection)
            }
        }
        // No hello in time: a port probe, or something that isn't Lantern.
        Task {
            try? await Task.sleep(for: Handshake.timeout)
            await self.dropIfStillPending(connection)
        }
    }

    private func handle(_ event: WireConnection.Event, from connection: WireConnection) async {
        switch event {
        case .ready:
            break // Wait for the host to introduce itself.
        case .message(let envelope):
            if envelope.plugin == .app {
                await handshake(envelope, from: connection)
            } else if peers[connection.id] != nil {
                if heldForInitialState[connection.id]?[envelope.plugin] != nil {
                    heldForInitialState[connection.id]?[envelope.plugin]?.append(envelope)
                } else {
                    await plugins[envelope.plugin]?.receive(envelope, from: connection.id)
                }
            }
            // Anything else from an unintroduced connection is ignored.
        case .closed:
            pending[connection.id] = nil
            syncing[connection.id] = nil
            heldForInitialState[connection.id] = nil
            if peers.removeValue(forKey: connection.id) != nil {
                Log.runtime.notice("Lantern: \(self.hostNames[connection.id] ?? "host", privacy: .public) disconnected")
                for plugin in plugins.values {
                    // Re-read after every await: a host may have connected (and sent its
                    // mocks) meanwhile, and must not lose them to a stale "last one gone".
                    await plugin.peerDidDisconnect(connection.id, isLast: peers.isEmpty)
                }
            }
            hostNames[connection.id] = nil
        }
    }

    private func handshake(_ envelope: Envelope, from connection: WireConnection) async {
        guard pending[connection.id] != nil,
              case .hello(let hostName, let hostVersion)? = try? envelope.hostMessage(of: AppChannel.self) else { return }
        await untilReady()
        guard pending[connection.id] != nil, let info = appInfo else { return }
        pending[connection.id] = nil

        guard Handshake.isCompatible(host: hostVersion, app: LanternService.protocolVersion) else {
            let incompatibility = Incompatibility(
                appName: info.appName, bundleID: info.bundleID, sdkVersion: LanternService.sdkVersion,
                appProtocolVersion: LanternService.protocolVersion, hostProtocolVersion: hostVersion
            )
            Log.runtime.error("Lantern: \(hostName, privacy: .public) speaks protocol v\(hostVersion), this SDK v\(LanternService.protocolVersion)")
            if let reply = try? Envelope(AppChannel.self, device: .incompatible(incompatibility)) {
                try? await connection.send(reply)
            }
            await connection.cancel()
            return
        }

        peers[connection.id] = connection
        syncing[connection.id] = []
        heldForInitialState[connection.id] = Dictionary(uniqueKeysWithValues: pluginOrder.map { ($0, []) })
        hostNames[connection.id] = hostName
        Log.runtime.notice("Lantern: \(hostName, privacy: .public) connected")
        if appInfo?.icon == nil, let iconTask {
            appInfo?.icon = await iconTask.value
        }
        guard let appInfo, let hello = try? Envelope(AppChannel.self, device: .hello(appInfo)) else { return }
        try? await connection.send(hello)
        // The initial state goes out in its own task, so this connection's messages keep being
        // read meanwhile: a plugin gets the host's as soon as its own initial state is out, and
        // the host's mock rules needn't wait for every log line recorded so far.
        Task { await self.sendInitialState(to: connection) }
    }

    private func sendInitialState(to connection: WireConnection) async {
        let peer = connection.id
        for id in pluginOrder {
            // Gone meanwhile: its plugins already heard it disconnect.
            guard peers[peer] != nil, let plugin = plugins[id] else { return }
            await plugin.peerDidConnect(peer)
            while let held = heldForInitialState[peer]?[id], !held.isEmpty {
                heldForInitialState[peer]?[id] = []
                for envelope in held {
                    // Mock rules delivered after their host left would stay with no one to remove them.
                    guard peers[peer] != nil else { return }
                    await plugin.receive(envelope, from: peer)
                }
            }
            heldForInitialState[peer]?[id] = nil
        }
        heldForInitialState[peer] = nil
        // History is out; now the live updates that arrived meanwhile, oldest first.
        while let queued = syncing[connection.id], !queued.isEmpty {
            syncing[connection.id] = []
            for envelope in queued {
                try? await connection.send(envelope)
            }
        }
        syncing[connection.id] = nil
    }

    private func dropIfStillPending(_ connection: WireConnection) async {
        guard pending.removeValue(forKey: connection.id) != nil else { return }
        await connection.cancel()
    }

    private static func makePlugins(for configuration: Lantern.Configuration) -> [any DevicePlugin] {
        let groupContainers = AppGroups.containers(configured: configuration.appGroups)
        return Lantern.Feature.allCases.filter(configuration.features.contains).compactMap { feature -> (any DevicePlugin)? in
            switch feature {
            case .defaults: DefaultsPlugin(groups: Array(groupContainers.keys))
            case .network: NetworkPlugin()
            case .logs: LogsPlugin(
                capturesSystemLog: configuration.capturesSystemLog,
                includesAppleSubsystems: configuration.includesAppleSubsystems
            )
            case .files: FilesPlugin(groupContainers: groupContainers)
            case .database: DatabasePlugin(groupContainers: groupContainers)
            case .push: PushPlugin.isSupported ? PushPlugin() : nil
            }
        }
    }
}
