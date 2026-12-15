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
actor DatabasePlugin: DevicePlugin {
    nonisolated let id = PluginID.database

    private let roots: SandboxRoots
    private var hub: Hub?

    init(root: URL = FilesPlugin.defaultRoot, groupContainers: [String: URL] = [:]) {
        roots = SandboxRoots(sandbox: root, groupContainers: groupContainers)
    }

    func activate(_ hub: Hub) { self.hub = hub }
    func deactivate() { hub = nil }

    // Finding databases walks the containers, so it waits for a host that opens the
    // database browser rather than running for every host that connects.
    func peerDidConnect(_ peer: PeerID) async {}

    func receive(_ envelope: Envelope, from peer: PeerID) async {
        guard let message = try? envelope.hostMessage(of: DatabaseChannel.self) else { return }
        await hub?.send(DatabaseChannel.self, handle(message), to: peer)
    }

    func handle(_ message: DatabaseChannel.HostMessage) -> DatabaseChannel.DeviceMessage {
        switch message {
        case .list:
            return .databases(roots.findDatabases())
        case .schema(let path):
            do {
                return .schema(try SQLiteReader.schema(of: roots.resolve(path).url, path: path))
            } catch {
                return .failure(path: path, requestID: nil, message: error.localizedDescription)
            }
        case .query(let query):
            do {
                return .result(try SQLiteReader.run(query, on: roots.resolve(query.path).url))
            } catch {
                return .failure(path: query.path, requestID: query.id, message: error.localizedDescription)
            }
        }
    }
}
