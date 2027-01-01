//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import Foundation
import LanternHost
import LanternKit
import Network
import Observation

/// All sessions the Mac app knows about, and the discovery that finds them:
///
/// - **This Mac** — probes the loopback port range ten times a second (Simulator apps share
///   the Mac's loopback; so do Mac apps using the SDK).
/// - **USB** — asks usbmuxd for cabled devices and probes the same ports through it: the two
///   ports a newly launched app would take ten times a second (fifty, right after an app on the
///   device went away), all of them less often.
///
/// Finding an app fast matters beyond the sidebar: its mock rules reach it only once Lantern
/// has connected, so a request the app makes before then goes to the network.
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
    private(set) var usbDeviceCount = 0

    /// Apps found but speaking another protocol version. Their ports aren't re-probed
    /// until they stop listening (the app quit or was updated and relaunched).
    private(set) var incompatibleApps: [Link.Route: Incompatibility] = [:]

    /// Apps running in the hidden Simulator clones Xcode makes for parallel (UI) testing.
    /// Each test launches and quits the app, which would flood the sidebar with sessions.
    /// Like incompatible apps, their ports aren't re-probed while they keep listening.
    private(set) var testRunRoutes: Set<Link.Route> = []

    /// Where the Simulator apps list is open, if anywhere: in a popover under the toolbar
    /// button, or a sheet (⇧⌘L, the welcome screen, the empty sidebar: shown whether or not the
    /// toolbar is). One at a time: opening either closes the other.
    enum SimulatorAppsPresentation { case popover, sheet }
    var simulatorApps: SimulatorAppsPresentation? {
        didSet { if oldValue == .popover, simulatorApps != .popover { popoverClosedAt = .now } }
    }
    /// A popover closes on the mouse-down of the click outside it; when that click is on its own
    /// toolbar button, the button's action follows on mouse-up and must not open it again.
    @ObservationIgnored private var popoverClosedAt = Date.distantPast

    /// The toolbar button: opens the popover, or closes it (the same click may already have).
    func toggleSimulatorAppsPopover() {
        if simulatorApps == .popover {
            simulatorApps = nil
        } else if Date.now.timeIntervalSince(popoverClosedAt) > 0.3 {
            simulatorApps = .popover
        }
    }

    /// For the menu command and buttons away from the toolbar.
    func showSimulatorApps() { simulatorApps = .sheet }

    /// An app running in a booted Simulator that Lantern can't see: built without the SDK and
    /// not relaunched with it. The sidebar offers to inspect it.
    struct UninspectedApp: Identifiable, Hashable {
        let app: SimulatorApp
        let device: SimulatorDevice
        var id: String { "\(device.udid)/\(app.bundleID)" }
    }

    /// The user's apps running in booted Simulators, as last seen.
    private var runningSimulatorApps: [UninspectedApp] = []

    /// Of those, the ones Lantern isn't talking to: no live session (one that just connected
    /// leaves at once) and not an app whose SDK speaks another protocol, which has Lantern
    /// inside already and would get a second copy.
    var uninspectedApps: [UninspectedApp] {
        // Found on this Mac's loopback, where Simulator apps listen; not one on a cabled device.
        let incompatible = Set(incompatibleApps.compactMap { route, app -> String? in
            if case .simulator = route { app.bundleID } else { nil }
        })
        return runningSimulatorApps.filter { item in
            // Any session from the app's own SDK, even one that has since dropped (the app went
            // to the background): relaunching it with Lantern inserted would only lose its state.
            // A session Lantern was inserted into keeps it out only while it's live.
            !incompatible.contains(item.app.bundleID) && !sessions.contains { session in
                (session.info?.isInjected != true || !session.status.isDisconnected)
                    && SimulatorProcesses.session(bundleID: session.bundleID, isSimulator: session.info?.isSimulator == true,
                                                  simulatorUDID: session.info?.simulatorUDID, isApp: item.app.bundleID, on: item.device.udid)
            }
        }
    }

    /// Response mock rules for every app, pushed to its live sessions when they change.
    let mocks: MockStore

    /// Something asked for from the sidebar couldn't be done; shown as an alert.
    var actionError: String?

    /// A mock rule open in the editor. Kept here, not in the session's views: a relaunch of the app
    /// moves the window to its new session, and mustn't take a half-written rule with it.
    struct MockDraft: Identifiable {
        let id = UUID()
        let bundleID: String
        let rule: MockRule
        let isNew: Bool
    }
    var mockDraft: MockDraft?

    func editMock(_ rule: MockRule, for bundleID: String) {
        mockDraft = MockDraft(bundleID: bundleID, rule: rule, isNew: !mocks.rules(for: bundleID).contains { $0.id == rule.id })
    }

    /// Saves a rule from the editor and selects it in Mocks. Opens Mocks when the rule didn't take
    /// effect or wasn't kept: that's where it says why.
    func saveMock(_ rule: MockRule, for bundleID: String) {
        mocks.save(rule, for: bundleID)
        guard let session = selectedSession, session.bundleID == bundleID else { return }
        session.mocksView.selection = [rule.id]
        if session.mocksError != nil || mocks.storageProblem != nil { session.tool = .mocks }
    }

    @ObservationIgnored private var links: [Link.Route: Link] = [:]
    /// An app just relaunched with Lantern: its session is selected when it connects.
    @ObservationIgnored private var expectedLaunch: (bundleID: String, udid: String, deadline: Date)?
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var simulatorTask: Task<Void, Never>?
    /// Each Simulator's installed apps, re-read only when an app runs that the last read didn't
    /// see at all (system apps and test runners are seen, only not kept).
    @ObservationIgnored private var installedApps: [String: [SimulatorApp]] = [:]
    @ObservationIgnored private var listedBundleIDs: [String: Set<String>] = [:]
    /// The apps seen running on the previous look. An app is offered only once it's been seen
    /// twice: an app with the SDK connects within one look, and shouldn't flash an Inspect button.
    @ObservationIgnored private var seenRunning: Set<String> = []
    /// Less often than discovery: each look is two `simctl` calls per booted Simulator.
    private let simulatorInterval: Duration = .seconds(4)
    private let recentLimit = 12
    /// A probe of a free loopback port is one refused `connect()`, so they can be frequent.
    private let scanInterval: Duration = .milliseconds(100)
    @ObservationIgnored private var usbScanTask: Task<Void, Never>?
    /// How often USB devices are listed again and all ports probed, those of apps Lantern won't link included.
    private let fullScanInterval: Duration = .milliseconds(1_500)
    /// A USB probe is a round trip through usbmuxd (about 0.7 ms): every 100 ms costs usbmuxd
    /// about 1% of a core, every 20 ms about 6%. So 20 ms only for a while after an app on that
    /// device went away, which is when one is about to launch again (Xcode's Run quits the old one).
    @ObservationIgnored private var expectingRelaunch: [Int: ContinuousClock.Instant] = [:]
    private let relaunchWindow: Duration = .seconds(30)
    private var usbScanInterval: Duration {
        let now = ContinuousClock.now
        return expectingRelaunch.values.contains { $0 > now } ? .milliseconds(20) : .milliseconds(100)
    }
    @ObservationIgnored private var usbDevices: [USBDevice] = []
    /// Apps on this Mac's loopback ring it as soon as they listen; see `Doorbell`.
    @ObservationIgnored private var doorbell: Doorbell?
    @ObservationIgnored private var isScanningLoopback = false
    @ObservationIgnored private var loopbackRescanNeeded = false
    @ObservationIgnored private var lastFullLoopbackScan: ContinuousClock.Instant?
    /// Links that brought an app (their hello came): when one on USB closes, a relaunch is likely.
    @ObservationIgnored private var adoptedLinks: Set<ObjectIdentifier> = []

    var selectedSession: Session? { sessions.first { $0.id == selection } }
    var liveSessions: [Session] { sessions.filter { !$0.status.isDisconnected } }
    var recentSessions: [Session] { sessions.filter(\.status.isDisconnected) }

    init(mocks: MockStore = MockStore()) {
        self.mocks = mocks
        mocks.onChange = { [weak self] bundleID in
            for session in self?.sessions ?? [] where session.bundleID == bundleID {
                session.pushMocks()
            }
        }
    }

    /// `-isolated`, for UI tests and screenshots: a copy of Lantern with only the demo app, which
    /// finds no real apps, serves no agents and keeps no mock rules on disk, so it can run next
    /// to a Lantern already in use without taking its apps, its socket or its rules.
    static let isIsolated = ProcessInfo.processInfo.arguments.contains("-isolated")

    func start() {
        if ProcessInfo.processInfo.arguments.contains("-demo") || Self.isIsolated {
            openDemo()
        }
        guard scanTask == nil, !Self.isIsolated else { return }
        // Keeps the library that Xcode schemes point at in step with this version of Lantern.
        Task.detached { _ = try? SimulatorLauncher.installLibrary() }
        doorbell = try? Doorbell { [weak self] in
            Task { @MainActor in await self?.scanLoopback() }
        }
        doorbell?.start()
        scanTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scanLoopback()
                try? await Task.sleep(for: self?.scanInterval ?? .seconds(2))
            }
        }
        usbScanTask = Task { [weak self] in
            var lastFullScan: ContinuousClock.Instant?
            while !Task.isCancelled {
                let isFull = lastFullScan.map { ContinuousClock.now - $0 >= self?.fullScanInterval ?? .zero } ?? true
                if isFull { lastFullScan = .now }
                await self?.scanUSB(isFull: isFull)
                try? await Task.sleep(for: self?.usbScanInterval ?? .seconds(2))
            }
        }
        simulatorTask = Task { [weak self] in
            while !Task.isCancelled {
                let wait = await self?.findUninspectedApps() ?? .seconds(4)
                try? await Task.sleep(for: wait)
            }
        }
    }

    func openDemo() {
        if let existing = sessions.first(where: \.isDemo) {
            selection = existing.id
            return
        }
        let session = Session(demo: DemoDevice(), mockStore: mocks)
        sessions.insert(session, at: 0)
        selection = session.id
    }

    #if DEBUG
    /// Snapshot hook: one made-up app running without Lantern, so the sidebar shows its section.
    func showUninspectedAppForSnapshot() {
        runningSimulatorApps = [UninspectedApp(
            app: SimulatorApp(bundleID: "com.example.notes", name: "Field Notes", bundlePath: "/nonexistent"),
            device: SimulatorDevice(udid: "SNAPSHOT", name: "iPhone 17 Pro", system: "iOS 26.1")
        )]
    }
    #endif

    /// The user's own apps (the ones `simctl listapps` calls User) running in booted Simulators.
    ///
    /// Only with an Xcode installed: `xcrun` without one offers to install the developer tools,
    /// and there's no Simulator to look at anyway. A look that fails keeps what the last one
    /// found, so one `simctl` hiccup doesn't empty the section for the next eight seconds.
    /// Returns how long to wait before the next look: longer while Lantern is hidden or no
    /// Simulator is booted, so it isn't starting `simctl` every few seconds for nothing.
    private func findUninspectedApps() async -> Duration {
        let idle: Duration = .seconds(15)
        guard Simctl.hasXcode else { return .seconds(3600) }
        // Covered by other windows or on another Space counts as hidden too.
        guard NSApplication.shared.occlusionState.contains(.visible) else { return idle }
        guard let devices = try? await SimulatorLauncher.bootedDevices() else { return simulatorInterval }
        guard !devices.isEmpty else {
            if !runningSimulatorApps.isEmpty { runningSimulatorApps = [] }
            seenRunning = []
            return idle
        }
        var found: [UninspectedApp] = []
        var seen: Set<String> = []
        for device in devices {
            guard let running = try? await SimulatorLauncher.runningBundleIDs(on: device.udid) else {
                let kept = runningSimulatorApps.filter { $0.device.udid == device.udid }
                found += kept
                seen.formUnion(kept.map(\.id))
                continue
            }
            // A UI test is driving this Simulator: relaunching its app would end the test.
            guard !running.contains(where: { $0.hasSuffix(".xctrunner") }) else { continue }
            // Re-read for an app not listed yet, or one whose bundle moved (Xcode reinstalls an app
            // under a new folder each build).
            let moved = (installedApps[device.udid] ?? []).contains {
                running.contains($0.bundleID) && !FileManager.default.fileExists(atPath: $0.bundlePath)
            }
            if moved || running.contains(where: { !$0.hasPrefix("com.apple.") && listedBundleIDs[device.udid]?.contains($0) != true }),
               let fresh = try? await SimulatorLauncher.installedApps(on: device.udid) {
                installedApps[device.udid] = fresh
                // Remembered whether kept or not, so a running app listapps leaves out isn't a
                // reason to list again on every look. Only after a read that worked.
                listedBundleIDs[device.udid, default: []].formUnion(running)
            }
            for app in installedApps[device.udid] ?? [] where running.contains(app.bundleID) {
                let item = UninspectedApp(app: app, device: device)
                seen.insert(item.id)
                if seenRunning.contains(item.id) { found.append(item) }
            }
        }
        seenRunning = seen
        if found != runningSimulatorApps { runningSimulatorApps = found }
        return simulatorInterval
    }

    /// Relaunches a Simulator app with libLanternInject.dylib and selects it once it connects.
    func relaunchWithLantern(_ bundleID: String, on udid: String) async throws {
        // Before the launch: the app can connect while `simctl` is still reporting it.
        expectedLaunch = (bundleID, udid, .distantFuture)
        do {
            try await SimulatorLauncher.relaunchWithLantern(bundleID, on: udid, interceptsAllSessions: SimulatorLauncher.interceptsAllSessions)
            expectedLaunch?.deadline = .now.addingTimeInterval(20) // `nil` when it connected already
        } catch {
            expectedLaunch = nil
            throw error
        }
    }

    /// For the sidebar's menu, which has nowhere of its own to show an error.
    func relaunchOrAlert(_ session: Session, on udid: String) {
        Task {
            do {
                try await relaunchWithLantern(session.bundleID, on: udid)
            } catch {
                actionError = "Couldn't relaunch \(session.appName). \(error.localizedDescription)"
            }
        }
    }

    /// Whether a session can be taken off the list: not while its app is connected, which would
    /// bring it straight back.
    func canRemove(_ id: Session.ID) -> Bool {
        sessions.contains { $0.id == id && ($0.isDemo || $0.status.isDisconnected) }
    }

    /// Waits for an app on a Simulator to connect after `date`, for callers that relaunched it
    /// and want its session. Discovery itself polls, so a short poll here adds no lag.
    func connectedSession(bundleID: String, simulatorUDID: String, after date: Date, timeout: Duration = .seconds(15)) async -> Session? {
        let deadline = ContinuousClock.now + timeout
        while ContinuousClock.now < deadline {
            let session = liveSessions.first { session in
                session.bundleID == bundleID && session.info?.simulatorUDID == simulatorUDID && (session.connectedSince ?? .distantPast) >= date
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

    // MARK: - Loopback and USB

    /// A ring during a scan runs one more after it: the app that rang may have bound its port
    /// after this scan probed it. Rings can't make it scan more than about 100 times a second.
    private func scanLoopback() async {
        guard !isScanningLoopback else {
            loopbackRescanNeeded = true
            return
        }
        isScanningLoopback = true
        defer { isScanningLoopback = false }
        var started = ContinuousClock.now
        repeat {
            loopbackRescanNeeded = false
            started = .now
            let isFull = lastFullLoopbackScan.map { started - $0 >= fullScanInterval } ?? true
            if isFull { lastFullLoopbackScan = started }
            await probeLoopback(isFull: isFull)
            if loopbackRescanNeeded { try? await Task.sleep(until: started + .milliseconds(10)) }
        } while loopbackRescanNeeded
    }

    /// Ports of apps Lantern won't link (another protocol version, a UI test run) are probed
    /// only by full scans, to notice them going away: each probe costs the app an accepted
    /// connection.
    private func probeLoopback(isFull: Bool) async {
        // Probe quietly first; only open a real connection where something listens.
        let unlinked = LanternService.localPorts.filter { links[.simulator(port: $0)] == nil }
        let probed = isFull ? unlinked : unlinked.filter {
            incompatibleApps[.simulator(port: $0)] == nil && !testRunRoutes.contains(.simulator(port: $0))
        }
        let listening = await Task.detached { probed.filter(LoopbackProbe.isListening) }.value
        forgetIncompatible { route in
            if case .simulator(let port) = route { probed.contains(port) && !listening.contains(port) } else { false }
        }
        for port in listening where incompatibleApps[.simulator(port: port)] == nil && !testRunRoutes.contains(.simulator(port: port)) {
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { continue }
            open(.simulator(port: port)) { WireConnection(to: .hostPort(host: .ipv4(.loopback), port: nwPort)) }
        }

    }

    private func scanUSB(isFull: Bool) async {
        if isFull {
            usbDevices = await Task.detached { ((try? USBMux.listDevices()) ?? []).filter(\.isUSB) }.value
            usbDeviceCount = usbDevices.count
        }
        for device in usbDevices {
            // Each probe is a round trip through usbmuxd, so between full scans only the two
            // lowest ports nothing holds: an app takes the first free one when it launches.
            let unlinked = LanternService.localPorts.filter { links[.usb(deviceID: device.id, port: $0)] == nil }
            let probed = isFull ? unlinked : Array(unlinked.filter {
                incompatibleApps[.usb(deviceID: device.id, port: $0)] == nil && !testRunRoutes.contains(.usb(deviceID: device.id, port: $0))
            }.prefix(2))
            let listening = await Task.detached {
                probed.filter { USBMux.isListening(deviceID: device.id, port: $0) }
            }.value
            forgetIncompatible { route in
                if case .usb(device.id, let port) = route { probed.contains(port) && !listening.contains(port) } else { false }
            }
            for port in listening where incompatibleApps[.usb(deviceID: device.id, port: port)] == nil {
                open(.usb(deviceID: device.id, port: port)) { USBMux.connection(toDevice: device.id, port: port) }
            }
        }
    }

    private func open(_ route: Link.Route, _ makeConnection: () -> WireConnection) {
        guard links[route] == nil else { return }
        let link = Link(route: route, connection: makeConnection())
        links[route] = link
        link.onHello = { [weak self] link, info in self?.adopt(link, info: info) }
        link.onClose = { [weak self] link, reason in self?.linkDidClose(link, reason: reason) }
        link.onIncompatible = { [weak self] link, incompatibility in
            self?.incompatibleApps[link.route] = incompatibility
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
            adoptedLinks.insert(ObjectIdentifier(link))
            return existing
        }
        adoptedLinks.insert(ObjectIdentifier(link))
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

    private func forgetIncompatible(where isGone: (Link.Route) -> Bool) {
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
    private func linkDidClose(_ link: Link, reason: String?) {
        let hadApp = adoptedLinks.remove(ObjectIdentifier(link)) != nil
        guard links[link.route] === link else { return }
        links[link.route] = nil
        // Only an app that had connected: a stranger on the port would otherwise keep the fast
        // pace on, its link closing again after every hello timeout.
        if hadApp, case .usb(let deviceID, _) = link.route {
            expectingRelaunch[deviceID] = .now + relaunchWindow
        }
    }

    /// When the selected app is relaunched from Xcode, jump to its new session and carry on there.
    private func followRelaunch(of session: Session) {
        let previous = sessions.first { candidate in
            guard !candidate.isDemo, let info = session.info, let earlier = candidate.info else { return false }
            return info.isRelaunch(of: earlier, previousHasEnded: candidate.status.isDisconnected)
        }
        if let previous, previous.id == selection {
            session.resume(from: previous)
            selection = session.id
        } else if selection == nil {
            selection = session.id
        }
    }

    private func trimRecent() {
        // Never the one being read, however old.
        let stale = recentSessions.dropFirst(recentLimit).map(\.id).filter { $0 != selection }
        if !stale.isEmpty { remove(Set(stale)) }
    }
}
