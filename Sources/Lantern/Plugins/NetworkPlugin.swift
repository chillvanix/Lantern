//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

actor NetworkPlugin: DevicePlugin {
    nonisolated let id = PluginID.network

    private var hub: Hub?
    /// Each host's rules, in the order the hosts connected. The app uses them all, so one
    /// host connecting with no rules doesn't wipe another's.
    private var mocksByPeer: [PeerID: [MockRule]] = [:]
    private var mockPeers: [PeerID] = []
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
        mocksByPeer = [:]
        mockPeers = []
        ResponseMocks.shared.removeAll()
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
        switch try? envelope.hostMessage(of: NetworkChannel.self) {
        case .clear:
            NetworkRecorder.shared.transactions.removeAll()
            await hub?.send(NetworkChannel.self, .cleared)
        case .setMocks(let rules):
            if mocksByPeer.updateValue(rules, forKey: peer) == nil { mockPeers.append(peer) }
            applyMocks()
        case nil:
            break
        }
    }

    /// Mocks belong to the host that set them: when it goes, so do they, and the app talks
    /// to the real network again rather than to rules no one can see.
    func peerDidDisconnect(_ peer: PeerID, isLast: Bool) async {
        mocksByPeer[peer] = nil
        mockPeers.removeAll { $0 == peer }
        applyMocks()
    }

    private func applyMocks() {
        ResponseMocks.shared.replace(with: mockPeers.flatMap { mocksByPeer[$0] ?? [] })
    }
}
