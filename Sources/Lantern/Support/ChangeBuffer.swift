//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import os

/// A bounded, thread-safe history plus a queue of changes not yet sent to hosts.
///
/// Producers (`URLProtocol` callbacks, `Lantern.log` from any thread) need a synchronous,
/// ordered append, which is why this is a lock and not an actor. A consumer awaits
/// ``changes()`` — a coalescing signal, so a burst of 1,000 appends wakes it once — and
/// then drains ``takePending()`` in one batch. Each call to ``changes()`` is its own
/// subscription, so a plugin that stops and a new one that starts don't share a stream
/// that the first one ended.
///
/// Bounded twice: by element count and, optionally, by total cost (bytes) — whichever is
/// hit first evicts the oldest elements. The newest element always stays.
final class ChangeBuffer<Element: Identifiable & Sendable>: Sendable where Element.ID: Sendable {
    private struct State {
        var order: [Element.ID] = []
        var elements: [Element.ID: Element] = [:]
        var pending: [Element.ID] = []
        var pendingSet: Set<Element.ID> = []
        var costs: [Element.ID: Int] = [:]
        var totalCost = 0
    }

    let capacity: Int
    let maximumCost: Int
    private let cost: @Sendable (Element) -> Int
    private let subscribers = OSAllocatedUnfairLock(initialState: [UUID: AsyncStream<Void>.Continuation]())
    private let state = OSAllocatedUnfairLock(uncheckedState: State())

    init(capacity: Int, maximumCost: Int = .max, cost: @escaping @Sendable (Element) -> Int = { _ in 0 }) {
        self.capacity = capacity
        self.maximumCost = maximumCost
        self.cost = cost
    }

    /// A new subscription to change notifications; it ends when the iterating task does.
    func changes() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        subscribers.withLock { $0[id] = continuation }
        continuation.onTermination = { [subscribers] _ in
            subscribers.withLock { _ = $0.removeValue(forKey: id) }
        }
        return stream
    }

    private func signal() {
        for continuation in subscribers.withLock({ Array($0.values) }) {
            continuation.yield()
        }
    }

    /// Inserts or replaces an element by id.
    func upsert(_ element: Element) {
        let elementCost = cost(element)
        state.withLockUnchecked { state in
            if state.elements.updateValue(element, forKey: element.id) == nil {
                state.order.append(element.id)
            }
            setCost(elementCost, of: element.id, in: &state)
            if state.pendingSet.insert(element.id).inserted {
                state.pending.append(element.id)
            }
            evictIfNeeded(&state)
        }
        signal()
    }

    /// Mutates an existing element in place; ignored if it has been evicted.
    func update(_ id: Element.ID, _ body: (inout Element) -> Void) {
        let changed = state.withLockUnchecked { state -> Bool in
            guard var element = state.elements[id] else { return false }
            body(&element)
            state.elements[id] = element
            setCost(cost(element), of: id, in: &state)
            if state.pendingSet.insert(id).inserted {
                state.pending.append(id)
            }
            evictIfNeeded(&state)
            return true
        }
        if changed { signal() }
    }

    func element(_ id: Element.ID) -> Element? {
        state.withLockUnchecked { $0.elements[id] }
    }

    func history() -> [Element] {
        state.withLockUnchecked { state in state.order.compactMap { state.elements[$0] } }
    }

    func takePending() -> [Element] {
        state.withLockUnchecked { state in
            defer {
                state.pending.removeAll(keepingCapacity: true)
                state.pendingSet.removeAll(keepingCapacity: true)
            }
            // Evicted ids stay in `pending` for a while, but not in the set.
            return state.pending.compactMap { state.pendingSet.remove($0) == nil ? nil : state.elements[$0] }
        }
    }

    func removeAll() {
        state.withLockUnchecked { $0 = State() }
    }

    /// Ids kept for ``takePending()``, evicted ones included; for tests.
    var pendingCount: Int { state.withLockUnchecked { $0.pending.count } }
    var totalCost: Int { state.withLockUnchecked { $0.totalCost } }

    private func setCost(_ newCost: Int, of id: Element.ID, in state: inout State) {
        state.totalCost += newCost - (state.costs.updateValue(newCost, forKey: id) ?? 0)
    }

    private func evictIfNeeded(_ state: inout State) {
        while state.order.count > 1, state.order.count > capacity || state.totalCost > maximumCost {
            let evicted = state.order.removeFirst()
            state.elements[evicted] = nil
            state.totalCost -= state.costs.removeValue(forKey: evicted) ?? 0
            state.pendingSet.remove(evicted)
        }
        // With no one taking the changes, ids of evicted elements would pile up. Dropped once they
        // are the larger part, so this costs little per change.
        if state.pending.count > 64 + state.pendingSet.count * 2 {
            let live = state.pendingSet
            state.pending.removeAll { !live.contains($0) }
        }
    }
}

extension ChangeBuffer {
    /// Waits for changes, lets a burst settle for `interval`, then hands over one batch.
    func forEachBatch(coalescing interval: Duration = .milliseconds(150), _ body: ([Element]) async -> Void) async {
        for await _ in changes() {
            try? await Task.sleep(for: interval)
            guard !Task.isCancelled else { return }
            let batch = takePending()
            if !batch.isEmpty { await body(batch) }
        }
    }
}
