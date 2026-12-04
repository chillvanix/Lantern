//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Testing

@Suite("Reply router")
@MainActor
struct ReplyRouterTests {
    private let router = ReplyRouter()
    private let cleared: Envelope
    private let history: Envelope
    private let networkCleared: Envelope

    init() throws {
        cleared = try Envelope(LogsChannel.self, device: .cleared)
        history = try Envelope(LogsChannel.self, device: .history([]))
        networkCleared = try Envelope(NetworkChannel.self, device: .cleared)
    }

    /// Waits for `.cleared` on the logs channel; `delivery` says who else may see it.
    private func awaitCleared(
        delivery: ReplyRouter.Delivery = .shared,
        timeout: Duration = .seconds(10),
        send: @escaping () throws -> Void = {}
    ) -> Task<Void, any Error> {
        Task {
            try await router.expect(LogsChannel.self, delivery: delivery, within: timeout, after: send) { message in
                if case .cleared = message { () } else { nil }
            }
        }
    }

    /// Lets just-created request tasks run until `count` of them wait in the router.
    private func waitForPending(_ count: Int) async {
        for _ in 0..<1_000 where router.pendingCount < count {
            await Task.yield()
        }
    }

    @Test func answersWithTheFirstMatchingMessageOnItsChannel() async throws {
        let request = awaitCleared()
        await waitForPending(1)

        #expect(!router.deliver(networkCleared), "another plugin's message isn't offered")
        #expect(!router.deliver(history), "a message the answer rejects leaves the request waiting")
        #expect(router.pendingCount == 1)
        #expect(!router.deliver(cleared), "a shared answer still reaches the stores")

        try await request.value
        #expect(router.pendingCount == 0)
    }

    @Test func anExclusiveAnswerIsKeptFromTheStores() async throws {
        let request = awaitCleared(delivery: .exclusive)
        await waitForPending(1)

        #expect(router.deliver(cleared))
        try await request.value
    }

    @Test func oneMessageCanAnswerSeveralRequests() async throws {
        let first = awaitCleared()
        let second = awaitCleared()
        await waitForPending(2)

        _ = router.deliver(cleared)

        try await first.value
        try await second.value
    }

    @Test func timesOutWhenNoAnswerComes() async {
        let request = awaitCleared(timeout: .milliseconds(50))

        await #expect(throws: ReplyRouter.Timeout.self) { try await request.value }
        #expect(router.pendingCount == 0)
    }

    @Test func cancellingTheCallerEndsTheWait() async {
        let request = awaitCleared()
        await waitForPending(1)

        request.cancel()

        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(router.pendingCount == 0)
    }

    @Test func failAllFailsEveryWaiter() async {
        struct Gone: Error {}
        let first = awaitCleared()
        let second = awaitCleared(delivery: .exclusive)
        await waitForPending(2)

        router.failAll(with: Gone())

        await #expect(throws: Gone.self) { try await first.value }
        await #expect(throws: Gone.self) { try await second.value }
        #expect(router.pendingCount == 0)
    }

    @Test func aFailedSendFailsTheRequest() async {
        struct Unsendable: Error {}
        let request = awaitCleared { throw Unsendable() }

        await #expect(throws: Unsendable.self) { try await request.value }
        #expect(router.pendingCount == 0)
    }

    @Test func anAnswerThatThrowsFailsTheRequest() async {
        struct Refused: Error {}
        let request = Task {
            try await router.expect(LogsChannel.self, delivery: .exclusive, within: .seconds(10), after: {}, answer: { _ -> Void? in
                throw Refused()
            })
        }
        await waitForPending(1)

        #expect(router.deliver(cleared), "the message was the answer, an error one")
        await #expect(throws: Refused.self) { try await request.value }
    }
}
