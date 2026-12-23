//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Reads the app's SQLite databases, for hosts that can't reach its files themselves.
///
/// A Mac inspecting a Simulator app reads the databases from the app's container on its own
/// disk; this plugin answers for apps on a device. It reads the same way (``SQLiteReader``):
/// read-only, one short-lived connection per request, with time and size limits, so the app
/// keeps its databases to itself. Nothing is done until a host asks.
///
/// A host showing a database can watch it: while it does, the plugin compares the file's size
/// and date twice a second (``DatabaseFingerprint``) and says when they change.
actor DatabasePlugin: DevicePlugin {
    nonisolated let id = PluginID.database

    private let roots: SandboxRoots
    private var hub: Hub?
    /// The database each host watches, and how its files looked when last compared.
    private var watched: [PeerID: Watch] = [:]
    private var poller: Task<Void, Never>?

    private struct Watch {
        let path: String
        let url: URL
        var fingerprint: DatabaseFingerprint
    }

    init(root: URL = FilesPlugin.defaultRoot, groupContainers: [String: URL] = [:]) {
        roots = SandboxRoots(sandbox: root, groupContainers: groupContainers)
    }

    func activate(_ hub: Hub) { self.hub = hub }

    func deactivate() {
        hub = nil
        watched.removeAll()
        updatePoller()
    }

    func peerDidDisconnect(_ peer: PeerID, isLast: Bool) async {
        watched[peer] = nil
        updatePoller()
    }

    // Finding databases walks the containers, so it waits for a host that opens the
    // database browser rather than running for every host that connects.
    func peerDidConnect(_ peer: PeerID) async {}

    func receive(_ envelope: Envelope, from peer: PeerID) async {
        guard let message = try? envelope.hostMessage(of: DatabaseChannel.self) else { return }
        if case .watch = message { return await answer(message, from: peer) } // in the order they came
        // In a task of its own: the runtime delivers a host's messages one after another, so
        // waiting here would hold up everything else the host asks for while a statement runs.
        Task { await answer(message, from: peer) }
    }

    private func answer(_ message: DatabaseChannel.HostMessage, from peer: PeerID) async {
        guard let answer = await handle(message, from: peer) else { return }
        await hub?.send(DatabaseChannel.self, answer, to: peer)
    }

    // MARK: Watching

    /// Starts or stops watching for one host. Returns a failure to send when the path is refused.
    func watch(_ path: String?, for peer: PeerID) -> DatabaseChannel.DeviceMessage? {
        defer { updatePoller() }
        guard let path else {
            watched[peer] = nil
            return nil
        }
        // Asked again for the same database: keep comparing with what the host last saw.
        if watched[peer]?.path == path { return nil }
        do {
            let url = try roots.resolve(path).url
            watched[peer] = Watch(path: path, url: url, fingerprint: DatabaseFingerprint(of: url))
            return nil
        } catch {
            watched[peer] = nil
            return .failure(path: path, requestID: nil, message: error.localizedDescription)
        }
    }

    /// Compares every watched database with how it looked last time; returns the hosts to tell.
    func changedDatabases() -> [(peer: PeerID, path: String)] {
        var changed: [(PeerID, String)] = []
        for (peer, watch) in watched {
            let now = DatabaseFingerprint(of: watch.url)
            guard now != watch.fingerprint else { continue }
            watched[peer]?.fingerprint = now
            changed.append((peer, watch.path))
        }
        return changed
    }

    private func poll() async {
        for (peer, path) in changedDatabases() {
            await hub?.send(DatabaseChannel.self, .changed(path: path), to: peer)
        }
    }

    /// Polls only while some host watches.
    private func updatePoller() {
        if watched.isEmpty {
            poller?.cancel()
            poller = nil
        } else if poller == nil {
            poller = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for: DatabaseFingerprint.interval)
                    guard let self else { return }
                    await self.poll()
                }
            }
        }
    }

    /// The answer to a host's message; `nil` when there is none to send (a watch that worked).
    ///
    /// Reads run on ``SQLiteReader``'s queue, so the actor stays free meanwhile: a slow statement
    /// doesn't hold up the watch, and no thread of the app's shared pool is blocked.
    func handle(_ message: DatabaseChannel.HostMessage, from peer: PeerID) async -> DatabaseChannel.DeviceMessage? {
        let roots = roots
        switch message {
        case .list:
            return .databases((try? await SQLiteReader.perform { roots.findDatabases() }) ?? [])
        case .schema(let path):
            do {
                return .schema(try await SQLiteReader.perform { try SQLiteReader.schema(of: roots.resolve(path).url, path: path, reader: .app) })
            } catch {
                return .failure(path: path, requestID: nil, message: error.localizedDescription)
            }
        case .query(let query):
            do {
                return .result(try await SQLiteReader.perform { try SQLiteReader.run(query, on: roots.resolve(query.path).url, reader: .app) })
            } catch {
                return .failure(path: query.path, requestID: query.id, message: error.localizedDescription)
            }
        case .watch(let path):
            return watch(path, for: peer)
        }
    }
}
