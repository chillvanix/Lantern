//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Matches device messages to host requests that wait for an answer.
///
/// The wire protocol has no request ids: the window doesn't need them, because it only shows
/// whatever state the app last sent. A caller that needs *the* answer to its own question (the
/// MCP server reading a folder, say) registers what that answer looks like, and the router
/// hands it the first device message that fits.
@MainActor
public final class ReplyRouter {
    /// Whether the answer also reaches the session's stores, i.e. the window.
    public enum Delivery: Sendable {
        /// The answer is state the window shows too (a defaults snapshot, push status).
        case shared
        /// The answer is for the caller only: a folder listing must not move the window's
        /// file browser, and an error about a file the user never opened must not show an alert.
        case exclusive
    }

    /// No answer arrived in time.
    public struct Timeout: Error {}

    private struct Waiter {
        let plugin: PluginID
        let delivery: Delivery
        /// Offers a device message; returns `true` when it was the awaited answer (the
        /// continuation has then been resumed).
        let offer: (Envelope) -> Bool
        let fail: (any Error) -> Void
        let timer: Task<Void, Never>
    }

    private var waiters: [UUID: Waiter] = [:]

    public init() {}

    /// How many requests are waiting; for tests and diagnostics.
    public var pendingCount: Int { waiters.count }

    /// Runs `send`, then waits for the first device message on `channel` for which `answer`
    /// returns a value (or throws, which fails the request with that error). Throws
    /// ``Timeout`` when none arrives within `timeout`, and `CancellationError` when the
    /// calling task is cancelled first.
    public func expect<C: Channel, Reply: Sendable>(
        _ channel: C.Type,
        delivery: Delivery,
        within timeout: Duration,
        after send: () throws -> Void,
        answer: @escaping (C.DeviceMessage) throws -> Reply?
    ) async throws -> Reply {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Reply, any Error>) in
                let timer = Task { [weak self] in
                    guard (try? await Task.sleep(for: timeout)) != nil else { return }
                    self?.fail(id, with: Timeout())
                }
                waiters[id] = Waiter(
                    plugin: C.id,
                    delivery: delivery,
                    offer: { envelope in
                        guard let message = try? envelope.deviceMessage(of: C.self) else { return false }
                        do {
                            guard let reply = try answer(message) else { return false }
                            continuation.resume(returning: reply)
                        } catch {
                            continuation.resume(throwing: error)
                        }
                        return true
                    },
                    fail: { continuation.resume(throwing: $0) },
                    timer: timer
                )
                do {
                    try send()
                } catch {
                    fail(id, with: error)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.fail(id, with: CancellationError()) }
        }
    }

    /// Offers a device message to every waiter on its plugin. Returns `true` when an
    /// ``Delivery/exclusive`` waiter took it, so the stores must not see it.
    public func deliver(_ envelope: Envelope) -> Bool {
        var isClaimed = false
        for (id, waiter) in waiters where waiter.plugin == envelope.plugin && waiter.offer(envelope) {
            waiters[id] = nil
            waiter.timer.cancel()
            isClaimed = isClaimed || waiter.delivery == .exclusive
        }
        return isClaimed
    }

    /// Fails every request still waiting, e.g. because the app disconnected.
    public func failAll(with error: any Error) {
        for id in waiters.keys {
            fail(id, with: error)
        }
    }

    private func fail(_ id: UUID, with error: any Error) {
        guard let waiter = waiters.removeValue(forKey: id) else { return }
        waiter.timer.cancel()
        waiter.fail(error)
    }
}
