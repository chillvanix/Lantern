//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

actor NetworkPlugin: DevicePlugin {
    nonisolated let id = PluginID.network

    private var hub: Hub?
    private var streamTask: Task<Void, Never>?

    func activate(_ hub: Hub) {
        self.hub = hub
        streamTask = Task {
            await NetworkRecorder.shared.transactions.forEachBatch { batch in
                for chunk in batch.chunked(budget: Self.chunkBudget, size: Self.estimatedSize) {
                    await hub.send(NetworkChannel.self, .update(chunk))
                }
            }
        }
    }

    func deactivate() {
        streamTask?.cancel()
        hub = nil
    }

    /// History goes out as `.history(first chunk)` + `.update(rest…)`. One message could
    /// exceed the frame limit (bodies are base64 in JSON), and the host would drop the link.
    func peerDidConnect(_ peer: PeerID) async {
        guard let hub else { return }
        let chunks = NetworkRecorder.shared.transactions.history().chunked(budget: Self.chunkBudget, size: Self.estimatedSize)
        await hub.send(NetworkChannel.self, .history(chunks.first ?? []), to: peer)
        for chunk in chunks.dropFirst() {
            await hub.send(NetworkChannel.self, .update(chunk), to: peer)
        }
    }

    static let chunkBudget = 8 * 1024 * 1024

    static func estimatedSize(_ transaction: HTTPTransaction) -> Int {
        let bodies = (transaction.requestBody?.data.count ?? 0) + (transaction.responseBody?.data.count ?? 0)
        return bodies * 4 / 3 + 2_048 // base64 + headers and fields
    }

    func receive(_ envelope: Envelope, from peer: PeerID) async {
        guard case .clear = try? envelope.hostMessage(of: NetworkChannel.self) else { return }
        NetworkRecorder.shared.transactions.removeAll()
        await hub?.send(NetworkChannel.self, .cleared)
    }
}
