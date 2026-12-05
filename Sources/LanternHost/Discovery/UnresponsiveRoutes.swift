//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// Routes that accepted a connection but whose app never said hello, and when the host may
/// try each again.
///
/// The usual cause is an Android app in the background: Android freezes cached processes,
/// so the app's socket keeps listening while nothing reads from it. Without a pause the host
/// would reconnect at every scan, each attempt costing an adb forward and a 5 second hello
/// timeout, for as long as the app stays in the background. Instead each silent attempt
/// doubles the wait before the next one, up to ``longestDelay``, so an app brought back to
/// the front is still found within moments.
///
/// A value type with the clock passed in, so the policy is tested without waiting.
public struct UnresponsiveRoutes: Sendable, Equatable {
    /// The wait after the first silent attempt.
    public static let firstDelay: TimeInterval = 5
    /// The longest wait between two attempts.
    public static let longestDelay: TimeInterval = 30

    private struct Entry: Sendable, Equatable {
        var silentAttempts: Int
        var retryDate: Date
    }

    private var entries: [AppRoute: Entry] = [:]

    public init() {}

    /// Every route that is silent now, for telling the user about them.
    public var routes: Set<AppRoute> { Set(entries.keys) }

    /// A connection to `route` closed before the app said hello.
    public mutating func recordSilence(at route: AppRoute, now: Date) {
        let attempts = (entries[route]?.silentAttempts ?? 0) + 1
        entries[route] = Entry(silentAttempts: attempts, retryDate: now.addingTimeInterval(Self.delay(afterAttempts: attempts)))
    }

    /// The app at `route` said hello: it is answering again.
    public mutating func recordAnswer(at route: AppRoute) {
        entries[route] = nil
    }

    /// Whether the host should leave `route` alone for now.
    public func isWaiting(_ route: AppRoute, now: Date) -> Bool {
        guard let entry = entries[route] else { return false }
        return now < entry.retryDate
    }

    /// Forgets routes that stopped listening (the app quit): if it starts again it is a new
    /// process, and gets its first attempt at once.
    public mutating func forget(where isGone: (AppRoute) -> Bool) {
        entries = entries.filter { !isGone($0.key) }
    }

    /// 5, 10, 20, 30, 30, … seconds.
    static func delay(afterAttempts attempts: Int) -> TimeInterval {
        let doublings = Double(min(attempts - 1, 8))
        return min(firstDelay * pow(2, doublings), longestDelay)
    }
}
