//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Live view of `UserDefaults`: snapshots on demand, pushes on every change, edits from the host.
actor DefaultsPlugin: DevicePlugin {
    nonisolated let id = PluginID.defaults

    private var hub: Hub?
    /// App Groups to offer as suites (their plists live outside the app's own Library).
    private let groups: [String]

    init(groups: [String] = []) {
        self.groups = groups.sorted()
    }
    /// Suites any host has asked for; `nil` is `.standard`.
    private var watchedSuites: Set<String?> = [nil]
    private var observer: (any NSObjectProtocol)?
    private var refreshTask: Task<Void, Never>?

    func activate(_ hub: Hub) {
        self.hub = hub
        observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { [weak self] _ in
            Task { await self?.scheduleRefresh() }
        }
    }

    func deactivate() {
        observer.map(NotificationCenter.default.removeObserver)
        observer = nil
        refreshTask?.cancel()
        hub = nil
    }

    func peerDidConnect(_ peer: PeerID) async {
        await hub?.send(DefaultsChannel.self, .snapshot(Self.snapshot(suite: nil, groups: groups)), to: peer)
    }

    func receive(_ envelope: Envelope, from peer: PeerID) async {
        guard let message = try? envelope.hostMessage(of: DefaultsChannel.self) else { return }
        switch message {
        case .fetch(let suite):
            watchedSuites.insert(suite)
            await hub?.send(DefaultsChannel.self, .snapshot(Self.snapshot(suite: suite, groups: groups)), to: peer)
        case .set(let key, let value, let suite):
            await Self.write(value, forKey: key, suite: suite)
            scheduleRefresh()
        case .remove(let key, let suite):
            await Self.write(nil, forKey: key, suite: suite)
            scheduleRefresh()
        }
    }

    /// Writes on the main thread, where the app itself does: `UserDefaults` calls its observers
    /// (KVO, `didChangeNotification`, `@AppStorage`) on the thread that writes, and an app that
    /// updates its UI from them would do so off the main thread.
    @MainActor
    static func write(_ value: PlistValue?, forKey key: String, suite: String?) {
        let defaults = defaults(for: suite)
        if let value {
            defaults.set(value.foundationValue, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    /// `didChangeNotification` fires once per write; coalesce bursts into one snapshot.
    private func scheduleRefresh() {
        guard refreshTask == nil else { return }
        refreshTask = Task {
            try? await Task.sleep(for: .milliseconds(200))
            refreshTask = nil
            // An app no one inspects pays nothing; a host that connects gets a fresh snapshot.
            guard let hub, await hub.hasPeers() else { return }
            for suite in watchedSuites {
                await hub.send(DefaultsChannel.self, .snapshot(Self.snapshot(suite: suite, groups: groups)))
            }
        }
    }

    // MARK: - Reading

    private static func defaults(for suite: String?) -> UserDefaults {
        suite.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    static func snapshot(suite: String?, groups: [String] = []) -> DefaultsSnapshot {
        let domain = values(in: suite)
        let entries = domain
            .compactMap { key, value in PlistValue(foundation: value).map { DefaultsEntry(key: key, value: $0) } }
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        return DefaultsSnapshot(suite: suite, entries: entries, availableSuites: availableSuites(groups: groups))
    }

    /// Only the app's own domain — `dictionaryRepresentation()` would also return the
    /// global domain and registered defaults, hundreds of keys the app never wrote.
    private static func values(in suite: String?) -> [String: Any] {
        let name = suite ?? Bundle.main.bundleIdentifier ?? ""
        if let domain = UserDefaults.standard.persistentDomain(forName: name) {
            return domain
        }
        // App-group suites live outside the standard search list. Their dictionary also
        // contains the global, argument and registration domains; drop those keys.
        guard let suite, let defaults = UserDefaults(suiteName: suite) else { return [:] }
        let standard = UserDefaults.standard
        let foreign = Set(
            (standard.persistentDomain(forName: UserDefaults.globalDomain)?.keys.map { $0 } ?? [])
                + standard.volatileDomain(forName: UserDefaults.argumentDomain).keys
                + standard.volatileDomain(forName: UserDefaults.registrationDomain).keys
        )
        return defaults.dictionaryRepresentation().filter { !foreign.contains($0.key) }
    }

    private static func availableSuites(groups: [String]) -> [String] {
        let preferences = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appending(path: "Preferences", directoryHint: .isDirectory)
        let own = Bundle.main.bundleIdentifier
        let files = (try? FileManager.default.contentsOfDirectory(atPath: preferences.path)) ?? []
        let local = files
            .filter { $0.hasSuffix(".plist") }
            .map { String($0.dropLast(".plist".count)) }
            .filter { $0 != own && !$0.hasPrefix("com.apple.") && isOwnSuite($0, hasContainer: FilesPlugin.hasContainer, bundleID: own) }
        return Array(Set(local + groups)).sorted()
    }

    /// A Mac app without the sandbox shares its Preferences folder with every other app. Of what's
    /// there, only the suites named after the app are taken for its own.
    static func isOwnSuite(_ suite: String, hasContainer: Bool, bundleID: String?) -> Bool {
        hasContainer || bundleID.map { suite.hasPrefix($0 + ".") } ?? false
    }
}
