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
///
/// Without ids, two rules stand in for them:
///
/// - **First asked, first answered.** The app answers a plugin's messages in the order they
///   arrive, so a message goes to the oldest ``Delivery/exclusive`` request it fits, and to
///   that one only. Two deletes in one folder both wait for "a listing of the folder"; the
///   first listing is the answer to the first delete.
/// - **Late answers are dropped.** An exclusive request that timed out or was cancelled leaves
///   a tombstone for a while (``abandonedAnswerLifetime``) that takes its answer if it still
///   comes, so the answer neither reaches the next request nor surprises the window.
@MainActor
public final class ReplyRouter {
    /// Whether the answer also reaches the session's stores, i.e. the window.
    public enum Delivery: Sendable {
        /// The answer is state the window shows too (a defaults snapshot, push status). Every
        /// shared request it fits gets it.
        case shared
        /// The answer is for the caller only: a folder listing must not move the window's
        /// file browser, and an error about a file the user never opened must not show an alert.
        /// Only the oldest exclusive request it fits gets it.
        case exclusive
    }

    /// No answer arrived in time.
    public struct Timeout: Error {}

    private struct Waiter {
        let id: UUID
        /// When it was registered, to tell the oldest; counts up.
        let order: Int
        let plugin: PluginID
        let delivery: Delivery
        /// Whether a device message is the awaited answer, without acting on it.
        let fits: (Envelope) -> Bool
        /// Offers a device message; returns `true` when it was the awaited answer (the
        /// continuation has then been resumed).
        let offer: (Envelope) -> Bool
        let fail: (any Error) -> Void
        let timer: Task<Void, Never>
    }

    /// An abandoned exclusive request whose answer may still arrive.
    private struct Tombstone {
        let order: Int
        let plugin: PluginID
        let fits: (Envelope) -> Bool
        let expiry: ContinuousClock.Instant
    }

    /// A standing subscription to device messages that answer no request (a database's
    /// `changed`). Unlike a request it has no timeout and leaves nothing behind when it ends.
    private struct Listener {
        let id: UUID
        let plugin: PluginID
        /// Takes a message it is for; returns whether it did.
        let take: (Envelope) -> Bool
        let end: () -> Void
    }

    /// Waiting requests, oldest first.
    private var waiters: [Waiter] = []
    private var listeners: [Listener] = []
    /// Abandoned exclusive requests, in the order they were given up.
    private var tombstones: [Tombstone] = []
    private var nextOrder = 0

    /// How long the answer to an abandoned exclusive request is still expected (and dropped).
    public let abandonedAnswerLifetime: Duration

    /// - Parameter abandonedAnswerLifetime: A minute, which covers an app that was only slow. One
    ///   paused in the debugger may answer later still; the window then sees that answer, as it
    ///   would one of its own.
    public init(abandonedAnswerLifetime: Duration = .seconds(60)) {
        self.abandonedAnswerLifetime = abandonedAnswerLifetime
    }

    /// How many requests are waiting; for tests and diagnostics.
    public var pendingCount: Int { waiters.count }

    /// How many abandoned requests still drop their late answer; for tests and diagnostics.
    public var abandonedCount: Int {
        pruneTombstones()
        return tombstones.count
    }

    /// Runs `send`, then waits for the first device message on `channel` for which `answer`
    /// returns a value (or throws, which fails the request with that error). Throws
    /// ``Timeout`` when none arrives within `timeout`, and `CancellationError` when the
    /// calling task is cancelled first.
    ///
    /// `answer` only looks at a message: it may be asked about one more than once.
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
                    self?.fail(id, with: Timeout(), isAbandoned: true)
                }
                nextOrder += 1
                waiters.append(Waiter(
                    id: id,
                    order: nextOrder,
                    plugin: C.id,
                    delivery: delivery,
                    fits: { envelope in
                        guard let message = try? envelope.deviceMessage(of: C.self) else { return false }
                        do {
                            return try answer(message) != nil
                        } catch {
                            return true // An error answer is still the answer.
                        }
                    },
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
                ))
                do {
                    try send()
                } catch {
                    fail(id, with: error, isAbandoned: false)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.fail(id, with: CancellationError(), isAbandoned: true) }
        }
    }

    /// Hands every device message on `channel` to `handler` until ``stopListening(_:)`` or the
    /// app disconnects (``failAll(with:)``, which calls `onEnd`). A message `handler` returns
    /// `true` for is taken: requests and the window don't see it.
    public func listen<C: Channel>(
        _ channel: C.Type, onEnd: @escaping () -> Void, _ handler: @escaping (C.DeviceMessage) -> Bool
    ) -> UUID {
        let id = UUID()
        listeners.append(Listener(
            id: id, plugin: C.id,
            take: { envelope in (try? envelope.deviceMessage(of: C.self)).map(handler) ?? false },
            end: onEnd
        ))
        return id
    }

    public func stopListening(_ id: UUID) {
        listeners.removeAll { $0.id == id }
    }

    /// Offers a device message to the waiters on its plugin: every ``Delivery/shared`` one,
    /// and the oldest ``Delivery/exclusive`` one it fits. Returns `true` when an exclusive
    /// request took it, or it was the late answer to an abandoned one, so the stores must not
    /// see it.
    public func deliver(_ envelope: Envelope) -> Bool {
        for listener in listeners where listener.plugin == envelope.plugin {
            if listener.take(envelope) { return true }
        }
        pruneTombstones()
        let fitting = waiters.filter { $0.plugin == envelope.plugin && ($0.delivery == .shared || $0.fits(envelope)) }
        for waiter in fitting where waiter.delivery == .shared {
            answer(waiter, with: envelope)
        }
        // The oldest exclusive request it answers, waiting or abandoned.
        let waiting = fitting.first { $0.delivery == .exclusive }
        let abandoned = tombstones.indices
            .filter { tombstones[$0].plugin == envelope.plugin && tombstones[$0].fits(envelope) }
            .min { tombstones[$0].order < tombstones[$1].order }
        if let abandoned, tombstones[abandoned].order < waiting?.order ?? .max {
            tombstones.remove(at: abandoned)
            return true
        }
        guard let waiting else { return false }
        answer(waiting, with: envelope)
        return true
    }

    /// Fails every request still waiting, e.g. because the app disconnected, and ends every
    /// listener. Nothing more comes from that app, so no late answer is expected either.
    public func failAll(with error: any Error) {
        for waiter in waiters {
            fail(waiter.id, with: error, isAbandoned: false)
        }
        tombstones.removeAll()
        let ended = listeners
        listeners.removeAll()
        ended.forEach { $0.end() }
    }

    /// - Parameter isAbandoned: The request was sent and its answer may still come; an
    ///   exclusive one leaves a tombstone to drop it.
    private func fail(_ id: UUID, with error: any Error, isAbandoned: Bool) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.timer.cancel()
        if isAbandoned, waiter.delivery == .exclusive {
            tombstones.append(Tombstone(order: waiter.order, plugin: waiter.plugin, fits: waiter.fits, expiry: .now + abandonedAnswerLifetime))
        }
        waiter.fail(error)
    }

    private func answer(_ waiter: Waiter, with envelope: Envelope) {
        guard waiter.offer(envelope) else { return }
        waiters.removeAll { $0.id == waiter.id }
        waiter.timer.cancel()
    }

    private func pruneTombstones() {
        let now = ContinuousClock.Instant.now
        tombstones.removeAll { $0.expiry <= now }
    }
}
