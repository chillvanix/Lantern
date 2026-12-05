//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternKit

/// One way of finding Lantern apps: this Mac's loopback ports, cabled iOS devices through
/// usbmuxd, Android devices and emulators through adb.
///
/// The host polls every source on the same rhythm and treats what they find alike: it
/// opens a connection to each new route, and from the hello on, an app is an app wherever
/// it was found. A new way of reaching apps is a new conforming type; the polling, the
/// handshake and every tool stay as they are.
///
/// Implementations are called from a task off the main actor and may block briefly (a
/// loopback probe, a usbmuxd request, an adb command).
public protocol DiscoverySource: AnyObject, Sendable {
    /// Which routes this source reports.
    var kind: DiscoverySourceKind { get }

    /// Looks for apps once.
    ///
    /// - Parameter linked: routes the host already has a connection to. A source that has
    ///   to probe each route (a connect attempt per port) may skip them; one that gets the
    ///   whole picture in a single call may report them anyway.
    func scan(skipping linked: Set<AppRoute>) async -> DiscoveryReport

    /// A new, not yet started connection to a route the latest scan reported.
    func connection(to route: AppRoute) async throws -> WireConnection

    /// A connection this source made has closed: release whatever ``connection(to:)`` set
    /// up for it. The next scan reports its route again if the app is still listening.
    func connectionDidClose(_ connection: WireConnection) async

    /// The host is quitting: undo whatever outlives it on its own (adb keeps a forward until
    /// it is removed). Connections close with the host's process. Final: a source that
    /// sets something up for its connections must not let a ``connection(to:)`` still in
    /// flight leave anything behind afterwards.
    func releaseAll() async
}

public extension DiscoverySource {
    func connectionDidClose(_ connection: WireConnection) async {}
    func releaseAll() async {}
}

/// What one scan of a ``DiscoverySource`` found.
public struct DiscoveryReport: Sendable, Equatable {
    /// Whether the source could look at all.
    public enum Availability: Sendable, Equatable {
        case available
        /// The source can't run here, and why, in words for the user (adb isn't installed).
        /// A quiet state, not an error: most Macs never inspect an Android app.
        case unavailable(reason: String)
    }

    /// Routes where an app listens now.
    public var listening: Set<AppRoute>
    /// The devices this source can reach, by name, for the window's footer.
    public var devices: [String]
    public var availability: Availability
    /// Something the user can fix to find more apps (a device that waits for them to
    /// allow USB debugging), or `nil`.
    public var notice: String?

    public init(listening: Set<AppRoute> = [], devices: [String] = [], availability: Availability = .available, notice: String? = nil) {
        self.listening = listening
        self.devices = devices
        self.availability = availability
        self.notice = notice
    }

    public static func unavailable(_ reason: String) -> DiscoveryReport {
        DiscoveryReport(availability: .unavailable(reason: reason))
    }
}
