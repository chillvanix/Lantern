//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Observation

/// All sessions the Mac app knows about, and the discovery that finds them. Every couple
/// of seconds each ``DiscoverySource`` looks for apps, and the workspace connects to what
/// they find:
///
/// - **This Mac** — the loopback port range (Simulator apps share the Mac's loopback; so
///   do Mac apps using the SDK).
/// - **USB** — usbmuxd's cabled iOS devices, through which the same ports are probed.
/// - **Android** — adb's devices and emulators, and the Lantern sockets on each.
@MainActor @Observable
final class Workspace {
    private(set) var sessions: [Session] = []
    var selection: Session.ID?
    /// What each source found at its latest scan, for the sidebar's footer.
    private(set) var discovery: [DiscoverySourceKind: DiscoveryReport] = [:]

    /// Apps found but speaking another protocol version. Their routes aren't connected to
    /// again until they stop listening (the app quit or was updated and relaunched).
    private(set) var incompatibleApps: [AppRoute: Incompatibility] = [:]

    /// Apps running in the hidden Simulator clones Xcode makes for parallel (UI) testing.
    /// Each test launches and quits the app, which would flood the sidebar with sessions.
    /// Like incompatible apps, their routes aren't connected to while they keep listening.
    private(set) var testRunRoutes: Set<AppRoute> = []

    /// The "Inspect a Simulator App" sheet.
    var isShowingSimulatorApps = false

    /// Response mock rules for every app, pushed to its live sessions when they change.
    let mocks: MockStore

    @ObservationIgnored private let sources: [any DiscoverySource]
    @ObservationIgnored private var links: [AppRoute: Link] = [:]
    /// Routes whose connection is being set up (an adb forward takes a moment).
    @ObservationIgnored private var opening: Set<AppRoute> = []
    /// An app just relaunched with Lantern: its session is selected when it connects.
    @ObservationIgnored private var expectedLaunch: (bundleID: String, udid: String, deadline: Date)?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    private let recentLimit = 12
    private let scanInterval: Duration = .seconds(1.5)

    var selectedSession: Session? { sessions.first { $0.id == selection } }
    var liveSessions: [Session] { sessions.filter { !$0.status.isDisconnected } }
    var recentSessions: [Session] { sessions.filter(\.status.isDisconnected) }

    init(mocks: MockStore = MockStore(), sources: [any DiscoverySource] = Workspace.standardSources()) {
        self.mocks = mocks
        self.sources = sources
        mocks.onChange = { [weak self] bundleID in
            for session in self?.sessions ?? [] where session.bundleID == bundleID {
                session.pushMocks()
            }
        }
    }

    /// Every way the Mac app finds apps. adb is looked up anew at each scan, so the path
    /// chosen in Settings applies at once.
    nonisolated static func standardSources() -> [any DiscoverySource] {
        [LoopbackSource(), USBMuxSource(), AndroidSource(locator: { AndroidSettings.adbLocator })]
    }

    /// Stops looking for apps and removes what discovery set up outside this process (adb
    /// forwards), so quitting Lantern leaves nothing behind.
    func stop() async {
        scanTask?.cancel()
        scanTask = nil
        await withTaskGroup(of: Void.self) { group in
            for source in sources {
                group.addTask { await source.releaseAll() }
            }
        }
    }

    func start() {
        if ProcessInfo.processInfo.arguments.contains("-demo") {
            openDemo(platform: .android)
            openDemo()
        }
        guard scanTask == nil else { return }
        // Keeps the library that Xcode schemes point at in step with this version of Lantern.
        Task.detached { _ = try? SimulatorLauncher.installLibrary() }
        scanTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scan()
                try? await Task.sleep(for: self?.scanInterval ?? .seconds(2))
            }
        }
    }

    /// Opens the demo app of a platform, or selects it when it's open already.
    func openDemo(platform: Platform = .iOS) {
        if let existing = sessions.first(where: { $0.isDemo && $0.platform == platform }) {
            selection = existing.id
            return
        }
        let session = Session(demo: DemoDevice(platform: platform), mockStore: mocks)
        sessions.insert(session, at: 0)
        selection = session.id
    }

    /// Relaunches a Simulator app with libLanternInject.dylib and selects it once it connects.
    func relaunchWithLantern(_ bundleID: String, on udid: String) async throws {
        try await SimulatorLauncher.relaunchWithLantern(bundleID, on: udid, interceptsAllSessions: SimulatorLauncher.interceptsAllSessions)
        expectedLaunch = (bundleID, udid, .now.addingTimeInterval(20))
    }

    func remove(_ ids: Set<Session.ID>) {
        for session in sessions where ids.contains(session.id) {
            session.disconnect()
        }
        sessions.removeAll { ids.contains($0.id) }
        if let selection, ids.contains(selection) {
            self.selection = sessions.first?.id
        }
    }

    func removeDisconnected() {
        remove(Set(recentSessions.map(\.id)))
    }

    // MARK: - Discovery

    /// Asks every source at once, so a slow one (adb waiting on a device) doesn't hold up
    /// the others, then connects to whatever is new.
    private func scan() async {
        let linked = Set(links.keys).union(opening)
        let reports = await withTaskGroup(of: (Int, DiscoveryReport).self) { group in
            for (index, source) in sources.enumerated() {
                group.addTask { (index, await source.scan(skipping: linked)) }
            }
            var reports: [Int: DiscoveryReport] = [:]
            for await (index, report) in group {
                reports[index] = report
            }
            return reports
        }
        for (index, source) in sources.enumerated() {
            if let report = reports[index] { apply(report, from: source) }
        }
    }

    private func apply(_ report: DiscoveryReport, from source: any DiscoverySource) {
        // Unchanged reports aren't stored again, so the footer doesn't redraw every scan.
        if discovery[source.kind] != report { discovery[source.kind] = report }
        forgetIncompatible { route in route.source == source.kind && !report.listening.contains(route) }
        for route in report.listening where isNew(route) {
            open(route, via: source)
        }
    }

    private func isNew(_ route: AppRoute) -> Bool {
        links[route] == nil && !opening.contains(route) && incompatibleApps[route] == nil && !testRunRoutes.contains(route)
    }

    private func open(_ route: AppRoute, via source: any DiscoverySource) {
        opening.insert(route)
        Task { [weak self] in
            // A route that can't be reached now (the app just quit) is tried again only if
            // the next scan still reports it.
            let connection = try? await source.connection(to: route)
            self?.opening.remove(route)
            if let connection { self?.link(connection, at: route, from: source) }
        }
    }

    private func link(_ connection: WireConnection, at route: AppRoute, from source: any DiscoverySource) {
        let link = Link(route: route, connection: connection)
        links[route] = link
        link.onHello = { [weak self] link, info in self?.adopt(link, info: info) }
        link.onIncompatible = { [weak self] link, incompatibility in
            self?.incompatibleApps[link.route] = incompatibility
        }
        link.onClose = { [weak self] link, _ in
            self?.linkDidClose(link)
            Task { await source.connectionDidClose(connection) }
        }
        link.start()
    }

    private func adopt(_ link: Link, info: AppInfo) -> Session? {
        if Self.isTestRun(info) {
            testRunRoutes.insert(link.route)
            return nil
        }
        if let existing = sessions.first(where: { $0.id == info.sessionID }) {
            // Already linked (a duplicate probe raced the first one): keep the first.
            guard !existing.hasLiveLink else { return nil }
            existing.attach(link)
            return existing
        }
        let session = Session(info: info)
        session.mockStore = mocks
        session.attach(link)
        sessions.insert(session, at: 0)
        followRelaunch(of: session)
        if let expected = expectedLaunch, expected.deadline > .now,
           expected.bundleID == info.bundleID, expected.udid == info.simulatorUDID {
            selection = session.id
            expectedLaunch = nil
        }
        trimRecent()
        return session
    }

    private func forgetIncompatible(where isGone: (AppRoute) -> Bool) {
        for route in incompatibleApps.keys where isGone(route) {
            incompatibleApps[route] = nil
        }
        testRunRoutes = testRunRoutes.filter { !isGone($0) }
    }

    /// Xcode's test clones live in `~/Library/Developer/XCTestDevices/<udid>/` instead of
    /// `CoreSimulator/Devices/`, and the app's sandbox sits inside its device's folder.
    static func isTestRun(_ info: AppInfo) -> Bool {
        info.isSimulator && info.sandboxPath.contains("/Library/Developer/XCTestDevices/")
    }

    /// The next scan finds the app again if it's still there.
    private func linkDidClose(_ link: Link) {
        guard links[link.route] === link else { return }
        links[link.route] = nil
    }

    /// When the selected app is relaunched from Xcode, jump to its new session.
    private func followRelaunch(of session: Session) {
        let previous = sessions.first { candidate in
            candidate.id != session.id && candidate.bundleID == session.bundleID && candidate.deviceName == session.deviceName
        }
        if selection == nil || (previous != nil && previous?.id == selection) {
            selection = session.id
        }
    }

    private func trimRecent() {
        let stale = recentSessions.dropFirst(recentLimit).map(\.id)
        if !stale.isEmpty { remove(Set(stale)) }
    }
}
