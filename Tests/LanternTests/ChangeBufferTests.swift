//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import Lantern

private struct Item: Identifiable, Sendable, Equatable {
    var id: Int
    var value: String
}

@Suite("Change buffer")
struct ChangeBufferTests {
    @Test func evictsOldestBeyondCapacity() {
        let buffer = ChangeBuffer<Item>(capacity: 3)
        (1...5).forEach { buffer.upsert(Item(id: $0, value: "\($0)")) }
        #expect(buffer.history().map(\.id) == [3, 4, 5])
    }

    @Test func coalescesPendingChangesPerElement() {
        let buffer = ChangeBuffer<Item>(capacity: 10)
        buffer.upsert(Item(id: 1, value: "a"))
        buffer.upsert(Item(id: 2, value: "b"))
        buffer.update(1) { $0.value = "a2" }

        #expect(buffer.takePending() == [Item(id: 1, value: "a2"), Item(id: 2, value: "b")])
        #expect(buffer.takePending().isEmpty)
    }

    /// With no one taking the changes, ids of evicted elements used to pile up without end.
    @Test func evictedElementsLeaveNothingBehind() {
        let buffer = ChangeBuffer<Item>(capacity: 10)
        for index in 0..<10_000 { buffer.upsert(Item(id: index, value: "")) }
        #expect(buffer.pendingCount < 100)
        #expect(buffer.takePending().map(\.id) == Array(9_990..<10_000))
    }

    @Test func survivesConcurrentWriters() async {
        let buffer = ChangeBuffer<Item>(capacity: 10_000)
        await withTaskGroup(of: Void.self) { group in
            for writer in 0..<8 {
                group.addTask {
                    for index in 0..<500 { buffer.upsert(Item(id: writer * 1_000 + index, value: "")) }
                }
            }
        }
        #expect(buffer.history().count == 4_000)
        #expect(buffer.takePending().count == 4_000)
    }
}

@Suite("Change buffer cost limit")
struct ChangeBufferCostTests {
    private struct Blob: Identifiable, Sendable {
        var id: Int
        var size: Int
    }

    @Test func evictsOldestWhenOverBudget() {
        let buffer = ChangeBuffer<Blob>(capacity: 100, maximumCost: 10) { $0.size }
        (1...4).forEach { buffer.upsert(Blob(id: $0, size: 4)) }
        #expect(buffer.history().map(\.id) == [3, 4])
        #expect(buffer.totalCost == 8)
    }

    @Test func growingAnElementCanEvictOthers() {
        let buffer = ChangeBuffer<Blob>(capacity: 100, maximumCost: 10) { $0.size }
        buffer.upsert(Blob(id: 1, size: 3))
        buffer.upsert(Blob(id: 2, size: 3))
        buffer.update(2) { $0.size = 9 } // response body arrived
        #expect(buffer.history().map(\.id) == [2])
        #expect(buffer.totalCost == 9)
    }

    @Test func keepsTheNewestEvenIfItAloneIsOverBudget() {
        let buffer = ChangeBuffer<Blob>(capacity: 100, maximumCost: 10) { $0.size }
        buffer.upsert(Blob(id: 1, size: 50))
        #expect(buffer.history().map(\.id) == [1])
    }
}

@Suite("Change buffer subscriptions")
struct ChangeBufferSubscriptionTests {
    private struct Item: Identifiable, Sendable { var id: Int }

    /// Lantern.stop() cancels the old consumer; a later start() must still get changes.
    @Test func aNewSubscriberWorksAfterAnOldOneWasCancelled() async throws {
        let buffer = ChangeBuffer<Item>(capacity: 10)
        let first = Task { for await _ in buffer.changes() {} }
        try await Task.sleep(for: .milliseconds(50))
        first.cancel()

        let received = Task { () -> Bool in
            for await _ in buffer.changes() { return true }
            return false
        }
        try await Task.sleep(for: .milliseconds(50))
        buffer.upsert(Item(id: 1))
        #expect(await received.value)
    }
}
