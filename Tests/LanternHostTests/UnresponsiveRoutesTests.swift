//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternHost

@Suite("Unresponsive routes")
struct UnresponsiveRoutesTests {
    private let frozen = AppRoute.adb(serial: "emulator-5554", socketName: "lantern_coffee.brew_100")
    private let other = AppRoute.adb(serial: "emulator-5554", socketName: "lantern_dev.notes_200")
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    @Test func anUnknownRouteIsTriedAtOnce() {
        #expect(!UnresponsiveRoutes().isWaiting(frozen, now: start))
    }

    @Test func eachSilentAttemptDoublesTheWaitUpToTheLongest() {
        let delays = (1...6).map(UnresponsiveRoutes.delay(afterAttempts:))
        #expect(delays == [5, 10, 20, 30, 30, 30])
        // A large count stays at the longest wait.
        #expect(UnresponsiveRoutes.delay(afterAttempts: 10_000) == UnresponsiveRoutes.longestDelay)
    }

    @Test func aSilentRouteWaitsUntilItsRetryDate() {
        var routes = UnresponsiveRoutes()
        routes.recordSilence(at: frozen, now: start)
        #expect(routes.isWaiting(frozen, now: start.addingTimeInterval(4.9)))
        #expect(!routes.isWaiting(frozen, now: start.addingTimeInterval(5)))
        #expect(!routes.isWaiting(other, now: start))

        // Silent again: twice as long, counted from the new attempt.
        let second = start.addingTimeInterval(6)
        routes.recordSilence(at: frozen, now: second)
        #expect(routes.isWaiting(frozen, now: second.addingTimeInterval(9.9)))
        #expect(!routes.isWaiting(frozen, now: second.addingTimeInterval(10)))
        #expect(routes.routes == [frozen])
    }

    @Test func anAnswerClearsTheRoute() {
        var routes = UnresponsiveRoutes()
        routes.recordSilence(at: frozen, now: start)
        routes.recordSilence(at: frozen, now: start)
        routes.recordAnswer(at: frozen)
        #expect(!routes.isWaiting(frozen, now: start))
        #expect(routes.routes.isEmpty)

        // The next silence starts again from the shortest wait.
        routes.recordSilence(at: frozen, now: start)
        #expect(!routes.isWaiting(frozen, now: start.addingTimeInterval(UnresponsiveRoutes.firstDelay)))
    }

    @Test func routesThatStoppedListeningAreForgotten() {
        var routes = UnresponsiveRoutes()
        routes.recordSilence(at: frozen, now: start)
        routes.recordSilence(at: other, now: start)
        routes.forget { $0 == frozen }
        #expect(routes.routes == [other])
        #expect(!routes.isWaiting(frozen, now: start))
    }
}
