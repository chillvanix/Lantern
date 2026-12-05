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
///
/// Main-actor isolated, so `Sendable`: the MCP server's connections hold it from other
/// threads and call into it on the main actor (`Workspace+Inspector.swift`). Implied by the
/// isolation, but the compiler wants it stated here, in the class's own file, for the
/// `LanternInspector` conformance declared in another one.
@MainActor @Observable
// swiftlint:disable:next redundant_sendable
final class Workspace: Sendable {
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

    /// Routes that took a connection but whose app never said hello: an Android app frozen
    /// in the background, typically. They are tried again less and less often.
    private(set) var unresponsiveRoutes = UnresponsiveRoutes()

    /// The "Inspect a Simulator App" sheet.
    var isShowingSimulatorApps = false
    /// The "Inspect an Android App" sheet.
    var isShowingAndroidApps = false

    /// Response mock rules for every app, pushed to its live sessions when they change.
    let mocks: MockStore

    @ObservationIgnored private let sources: [any DiscoverySource]
    @ObservationIgnored private var links: [AppRoute: Link] = [:]
    /// Connections being set up (an adb forward takes a moment), by route. ``stop()`` waits
    /// for them, so none finishes after the sources released what they had set up.
    @ObservationIgnored private var openings: [AppRoute: Task<Void, Never>] = [:]
    /// Set by ``stop()``: the app is quitting and opens no more connections.
    @ObservationIgnored private var isStopped = false
    /// An app just started with Lantern: its session is selected when it connects.
    @ObservationIgnored private var expectedLaunch: (bundleID: String, target: LaunchTarget, deadline: Date)?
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
    /// forwards), so quitting Lantern leaves nothing behind. Connections still being set up
    /// are waited for first; the sources then release theirs too.
    func stop() async {
        isStopped = true
        scanTask?.cancel()
        scanTask = nil
        for opening in openings.values {
            await opening.value
        }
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
        expectLaunch(of: bundleID, on: .simulator(udid: udid))
    }

    /// Starts Lantern's agent in an Android app built without the SDK, by restarting the app
    /// with it or by attaching it to the running process, and selects the app once it connects.
    func startLantern(inAndroidApp packageName: String, on serial: String, attaching: Bool) async throws {
        let launcher = try await AndroidAgent.launcher()
        if attaching {
            try await launcher.attach(packageName, on: serial)
        } else {
            try await launcher.relaunch(packageName, on: serial)
        }
        expectLaunch(of: packageName, on: .android(serial: serial))
    }

    private func expectLaunch(of bundleID: String, on target: LaunchTarget) {
        expectedLaunch = (bundleID, target, .now.addingTimeInterval(20))
    }

    /// Waits for an app on a device to connect after `date`, for callers that started it and
    /// want its session. Discovery itself polls, so a short poll here adds no lag.
    func connectedSession(bundleID: String, on target: LaunchTarget, after date: Date, timeout: Duration = .seconds(15)) async -> Session? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            let session = liveSessions.first { session in
                session.bundleID == bundleID && session.runs(on: target) && (session.connectedSince ?? .distantPast) >= date
            }
            if let session { return session }
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return nil }
        }
        return nil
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
    /// the others, then connects to whatever is new. Called by the scan loop, and by tests.
    func scan() async {
        let linked = Set(links.keys).union(openings.keys)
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
        guard !isStopped else { return }
        for (index, source) in sources.enumerated() {
            if let report = reports[index] { apply(report, from: source) }
        }
    }

    private func apply(_ report: DiscoveryReport, from source: any DiscoverySource) {
        // Unchanged reports aren't stored again, so the footer doesn't redraw every scan.
        if discovery[source.kind] != report { discovery[source.kind] = report }
        forgetRoutes { route in route.source == source.kind && !report.listening.contains(route) }
        for route in report.listening where isNew(route) {
            open(route, via: source)
        }
    }

    private func isNew(_ route: AppRoute) -> Bool {
        links[route] == nil && openings[route] == nil && incompatibleApps[route] == nil && !testRunRoutes.contains(route)
            && !unresponsiveRoutes.isWaiting(route, now: .now)
    }

    private func open(_ route: AppRoute, via source: any DiscoverySource) {
        openings[route] = Task { [weak self] in
            // A route that can't be reached now (the app just quit) is tried again only if
            // the next scan still reports it.
            let connection = try? await source.connection(to: route)
            guard let self else { return }
            openings[route] = nil
            // Once stopping, the source's release takes care of what it set up for this one.
            if let connection, !isStopped { link(connection, at: route, from: source) }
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
        unresponsiveRoutes.recordAnswer(at: link.route)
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
           expected.bundleID == info.bundleID, session.runs(on: expected.target) {
            selection = session.id
            expectedLaunch = nil
        }
        trimRecent()
        return session
    }

    /// Forgets what was learned about routes that stopped listening: an app that listens
    /// there again is a new process, and gets a fresh connection at once.
    private func forgetRoutes(where isGone: (AppRoute) -> Bool) {
        for route in incompatibleApps.keys where isGone(route) {
            incompatibleApps[route] = nil
        }
        testRunRoutes = testRunRoutes.filter { !isGone($0) }
        // Written only when something goes, since the sidebar's footer observes it.
        if unresponsiveRoutes.routes.contains(where: isGone) {
            unresponsiveRoutes.forget(where: isGone)
        }
    }

    /// Xcode's test clones live in `~/Library/Developer/XCTestDevices/<udid>/` instead of
    /// `CoreSimulator/Devices/`, and the app's sandbox sits inside its device's folder.
    static func isTestRun(_ info: AppInfo) -> Bool {
        info.isSimulator && info.sandboxPath.contains("/Library/Developer/XCTestDevices/")
    }

    /// The next scan finds the app again if it's still there; one that never said hello
    /// waits a while first (see ``UnresponsiveRoutes``).
    private func linkDidClose(_ link: Link) {
        guard links[link.route] === link else { return }
        links[link.route] = nil
        if !link.receivedHello {
            unresponsiveRoutes.recordSilence(at: link.route, now: .now)
        }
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
