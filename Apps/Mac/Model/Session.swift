//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Observation

enum Tool: String, CaseIterable, Identifiable {
    case overview, defaults, network, mocks, logs, files, database, push

    var id: Self { self }

    var title: String {
        switch self {
        case .overview: "Overview"
        case .defaults: "Defaults"
        case .network: "Network"
        case .mocks: "Mocks"
        case .logs: "Logs"
        case .files: "Files"
        case .database: "Database"
        case .push: "Push"
        }
    }

    var plugin: PluginID? {
        switch self {
        case .overview: nil
        case .defaults: .defaults
        case .network, .mocks: .network
        case .logs: .logs
        case .files: .files
        case .database: .database
        case .push: .push
        }
    }

    var systemImage: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .defaults: "slider.horizontal.3"
        case .network: "network"
        case .mocks: "theatermasks"
        case .logs: "text.alignleft"
        case .files: "folder"
        case .database: "cylinder.split.1x2"
        case .push: "bell.badge"
        }
    }
}

/// One running instance of an inspected app. Survives disconnects, so its logs and
/// requests stay readable after the app crashes or is relaunched.
@MainActor @Observable
final class Session: Identifiable {
    enum Status: Equatable {
        case connecting
        case connected
        case disconnected(reason: String?)

        var isDisconnected: Bool { if case .disconnected = self { true } else { false } }
    }

    let id: UUID
    private(set) var info: AppInfo?
    private(set) var status: Status = .connecting
    private(set) var route: Link.Route?
    private(set) var connectedSince: Date?
    private(set) var disconnectedAt: Date?
    let isDemo: Bool
    var tool: Tool = .overview

    let defaults = DefaultsStore()
    let network = NetworkStore()
    let logs = LogStore()
    let files = FileStore()
    let databases = DatabaseStore()
    let push = PushStore()

    var defaultsView = DefaultsViewState()
    var networkView = NetworkViewState()
    var logsView = LogsViewState()
    var filesView = FilesViewState()
    var mocksView = MocksViewState()

    /// Something the user asked for couldn't be done; shown as an alert over any tool.
    var actionError: String?
    /// Shared by every session (set by the workspace); rules are kept per bundle ID.
    @ObservationIgnored var mockStore: MockStore?
    /// The app couldn't be sent its mock rules (they're over the message size limit).
    private(set) var mocksError: String?

    @ObservationIgnored private var link: Link?
    @ObservationIgnored private var demoDevice: DemoDevice?
    /// Requests waiting for the app's answer (the `AppConnection` requests).
    @ObservationIgnored let replies = ReplyRouter()
    /// A Simulator app's App Group containers, looked up once with `simctl`. A task, so that
    /// callers asking at the same time (the window and an agent) share one lookup.
    @ObservationIgnored private var groupContainerLookup: Task<[String: URL]?, Never>?
    /// When the last lookup failed.
    @ObservationIgnored private var groupContainersFailed: ContinuousClock.Instant?

    init(info: AppInfo) {
        self.id = info.sessionID
        self.info = info
        self.isDemo = false
        push.restoreDraft(for: info.bundleID)
        connectStores()
    }

    /// A session backed by an in-memory fake device, for trying Lantern without an app.
    init(demo device: DemoDevice, mockStore: MockStore? = nil) {
        self.id = device.info.sessionID
        self.isDemo = true
        self.mockStore = mockStore
        self.demoDevice = device
        connectStores()
        device.attach(to: self)
    }

    // MARK: - Display

    var appName: String { info?.appName ?? "Unknown App" }
    var bundleID: String { info?.bundleID ?? "" }
    var deviceName: String { info?.deviceName ?? "Unknown Device" }
    var systemDescription: String { info.map { "\($0.systemName) \($0.systemVersion)" } ?? "" }
    var hasLiveLink: Bool { link != nil }
    /// Whether messages sent now reach an app: a live link, or the in-memory demo device.
    var isReachable: Bool { isDemo || hasLiveLink }

    // MARK: - Connection

    func attach(_ link: Link) {
        self.link?.cancel()
        self.link = link
        route = link.route
        status = .connected
        connectedSince = .now
        disconnectedAt = nil
        pushMocks()
    }

    func linkDidClose(_ link: Link, reason: String?) {
        guard link === self.link else { return }
        self.link = nil
        status = .disconnected(reason: reason)
        disconnectedAt = .now
        replies.failAll(with: SessionError.disconnected(appName: appName))
        files.connectionLost(appName: appName)
    }

    func disconnect() {
        link?.cancel()
    }

    /// Sends a message from the window; a failure is shown as an alert.
    func send<C: Channel>(_ channel: C.Type, _ message: C.HostMessage) {
        guard requireConnection() else { return }
        do {
            deliver(try Envelope(checked: channel, host: message))
        } catch {
            actionError = error.localizedDescription
        }
    }

    /// Whether the app can be asked for something; if not, says so.
    private func requireConnection() -> Bool {
        if !isReachable { actionError = SessionError.disconnected(appName: appName).localizedDescription }
        return isReachable
    }

    func deliver(_ envelope: Envelope) {
        if let demoDevice {
            demoDevice.receive(envelope)
        } else {
            link?.send(envelope)
        }
    }

    /// Routes a device message to the store that owns its plugin.
    func receive(_ envelope: Envelope) {
        // An answer only the request that asked for it should see, unless the window asked
        // the same question (the user opened the folder an agent is listing, say).
        if replies.deliver(envelope), !files.isAwaiting(envelope) { return }
        do {
            switch envelope.plugin {
            case .app:
                if case .hello(let info) = try envelope.deviceMessage(of: AppChannel.self), info.sessionID == id {
                    self.info = info
                    // Reattached while looking at another suite: the app only pushes `.standard`.
                    if let suite = defaults.suite { send(DefaultsChannel.self, .fetch(suite: suite)) }
                    // Likewise with folders: it only pushes the root.
                    if !files.path.isEmpty { openDirectory(files.path) }
                    if isDemo {
                        status = .connected
                        connectedSince = .now
                        // `attach(_:)` sends real apps their rules; the demo only now has `info`.
                        pushMocks()
                    }
                }
            case .defaults: defaults.apply(try envelope.deviceMessage(of: DefaultsChannel.self))
            case .network: network.apply(try envelope.deviceMessage(of: NetworkChannel.self))
            case .logs: logs.apply(try envelope.deviceMessage(of: LogsChannel.self))
            case .files:
                let message = try envelope.deviceMessage(of: FilesChannel.self)
                if case .chunk(let chunk) = message {
                    if let next = files.receive(chunk) { send(FilesChannel.self, .readChunk(path: chunk.path, offset: next)) }
                } else {
                    files.apply(message)
                }
            case .push: push.apply(try envelope.deviceMessage(of: PushChannel.self))
            default: break // A plugin this version of the app doesn't know about.
            }
        } catch {
            print("Lantern: could not decode \(envelope.plugin.rawValue) message: \(error)")
        }
    }
}

// MARK: - Databases

extension Session {
    private func connectStores() {
        files.onActionError = { [weak self] in self?.actionError = $0 }
        databases.source = { [weak self] in
            guard let self else { return .failure(CancellationError()) }
            return await self.databaseSource()
        }
    }

    /// Where this app's databases are read from right now: the Simulator container when the
    /// Mac can see it, else the app (see ``DatabaseSources``).
    func databaseSource() async -> Result<any DatabaseSource, any Error> {
        if let demoDevice {
            return .success(ContainerDatabases(roots: SandboxRoots(sandbox: demoDevice.databaseContainer())))
        }
        guard let info else { return .failure(SessionError.disconnected(appName: appName)) }
        let groups = await groupContainers(of: info)
        return DatabaseSources.source(for: info, connection: self, groupContainers: groups)
            .mapError { $0 as any Error }
    }

    private func groupContainers(of info: AppInfo) async -> [String: URL] {
        guard info.isSimulator, let udid = info.simulatorUDID else { return [:] }
        // One failed `simctl` mustn't hide the containers until a relaunch, but with the Simulator
        // shut down every one fails, and each statement would wait for the next.
        if let groupContainersFailed, .now - groupContainersFailed < .seconds(30) { return [:] }
        let lookup = groupContainerLookup ?? Task {
            guard let result = try? await Simctl.run(["get_app_container", udid, info.bundleID, "groups"]), result.status == 0 else { return nil }
            return DatabaseSources.parseGroupContainers(result.output)
        }
        groupContainerLookup = lookup
        if let containers = await lookup.value { return containers }
        groupContainerLookup = nil
        groupContainersFailed = .now
        return [:]
    }

    func listDatabases() async throws -> [DatabaseFile] {
        try await databaseSource().get().databases()
    }

    func databaseSchema(_ path: String) async throws -> DatabaseSchema {
        try await databaseSource().get().schema(of: path)
    }

    func runDatabaseQuery(_ query: DatabaseQuery) async throws -> QueryResult {
        try await databaseSource().get().run(query)
    }
}

// MARK: - Requests

/// Gives the session the requests that wait for the app's answer (`fetchDefaults`,
/// `listDirectory`, …), which the MCP tools use.
extension Session: AppConnection {
    /// Deletes a file or folder. The answer is the caller's, but when the window is showing
    /// the folder it was in, the window sees the item go too.
    func removeFile(_ path: String) async throws {
        let parent = try await removeItem(at: path)
        if files.listing?.path == parent.path {
            files.apply(.listing(parent))
        }
    }
}

// MARK: - Intents

extension Session {
    /// Picks up where the app's previous launch was left: the same tool, filters, suite, folder and
    /// statement. Selections stay behind, they point at things of that launch.
    func resume(from previous: Session) {
        tool = previous.tool
        defaultsView = previous.defaultsView
        networkView = previous.networkView
        networkView.selection = nil
        logsView = previous.logsView
        logsView.selection = []
        filesView = previous.filesView
        filesView.selection = nil
        mocksView = previous.mocksView
        // Asked for when the app's hello is handled, right after this.
        defaults.select(suite: previous.defaults.suite)
        files.beginLoading(previous.files.path)
        databases.resume(from: previous.databases)
    }

    func selectSuite(_ suite: String?) {
        guard requireConnection() else { return }
        defaults.select(suite: suite)
        defaultsView.selection = nil
        send(DefaultsChannel.self, .fetch(suite: suite))
    }

    func setDefault(_ key: String, to value: PlistValue) {
        send(DefaultsChannel.self, .set(key: key, value: value, suite: defaults.suite))
    }

    func removeDefault(_ key: String) {
        send(DefaultsChannel.self, .remove(key: key, suite: defaults.suite))
    }

    func openDirectory(_ path: String) {
        guard requireConnection() else { return }
        files.beginLoading(path)
        send(FilesChannel.self, .list(path: path))
    }

    func previewFile(_ path: String) {
        guard isReachable else {
            return files.failPreview(path, SessionError.disconnected(appName: appName).localizedDescription)
        }
        files.beginPreview(path)
        send(FilesChannel.self, .read(path: path))
    }

    /// Saves a file of any size, in chunks.
    func downloadFile(_ path: String, to destination: URL) {
        guard requireConnection(), files.beginDownload(path, to: destination) else { return }
        send(FilesChannel.self, .readChunk(path: path, offset: 0))
    }

    /// Whether the app enabled the plugin behind a tool (old SDKs report what they have).
    /// A Simulator app's databases are read from its container, with or without the plugin.
    func supports(_ tool: Tool) -> Bool {
        guard let plugin = tool.plugin, let info else { return true }
        if tool == .database, isDemo || (info.isSimulator && FileManager.default.fileExists(atPath: info.sandboxPath)) { return true }
        return info.plugins.contains(plugin)
    }

    func deleteFile(_ path: String) {
        guard requireConnection() else { return }
        files.beginDelete(path)
        send(FilesChannel.self, .delete(path: path))
    }

    /// Whether pushes can be sent: Simulators only, for now. Works while the app isn't
    /// running too (that's how to test a cold start from a notification tap).
    var canSendPush: Bool { isDemo || info?.simulatorUDID != nil }

    /// Sends a push, keeps it in the Sent list, and returns how delivery went.
    @discardableResult
    func sendPush(_ text: String) async -> SentPush.Result {
        let id = push.record(text)
        let result = await attemptDelivery(of: text)
        push.finish(id, with: result)
        if result == .delivered, !isDemo {
            // Give Notification Center a moment, then ask the app what arrived.
            Task {
                try? await Task.sleep(for: .seconds(1))
                refreshPushStatus()
            }
        }
        return result
    }

    private func attemptDelivery(of text: String) async -> SentPush.Result {
        if let demoDevice {
            demoDevice.simulatePush(text)
            return .delivered
        }
        guard let info, let udid = info.simulatorUDID else {
            return .failed("Only Simulator apps can receive pushes from Lantern for now.")
        }
        switch SimulatorPush.validate(text) {
        case .failure(let failure):
            return .failed(failure.message)
        case .success(let payload):
            do {
                try await SimulatorPush.send(payload, bundleID: info.bundleID, simulatorUDID: udid)
                return .delivered
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    func refreshPushStatus() {
        guard isReachable else { return } // Asked by the view itself, so nothing to complain about.
        send(PushChannel.self, .refresh)
    }

    func clearDeliveredNotifications() { send(PushChannel.self, .clearDelivered) }

    /// The app forgets its requests too, and answers that it did. One that's gone can't: then only
    /// this Mac's copy is cleared.
    func clearNetwork() {
        guard isReachable else { return network.apply(.cleared) }
        send(NetworkChannel.self, .clear)
    }

    // MARK: Response mocks

    /// The app's SDK can answer requests with mock rules (0.5 and later).
    var supportsMocks: Bool { info?.capabilities?.contains(AppCapability.responseMocks) == true }

    var mocks: [MockRule] { mockStore?.rules(for: bundleID) ?? [] }

    /// Sends this app's rules; the app replaces whatever it had.
    func pushMocks() {
        guard supportsMocks, isReachable else { return }
        let message = NetworkChannel.HostMessage.setMocks(mocks)
        guard let envelope = try? Envelope(NetworkChannel.self, host: message) else { return }
        guard envelope.body.count < WireFrame.maximumHostMessageLength - 1_024 else {
            mocksError = "These rules add up to \(Format.bytes(envelope.body.count)) with their bodies, over the "
                + "\(Format.bytes(WireFrame.maximumHostMessageLength)) the app accepts at once. "
                + "The app keeps the rules it had; shorten or remove a large body."
            return
        }
        mocksError = nil
        deliver(envelope)
    }

    func clearLogs() {
        guard isReachable else { return logs.apply(.cleared) }
        send(LogsChannel.self, .clear)
    }
}
