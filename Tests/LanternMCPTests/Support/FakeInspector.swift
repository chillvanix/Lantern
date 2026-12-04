//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import LanternMCP

/// An in-memory Lantern host: sessions with recorded data, and a mock store. It answers like
/// the Mac app's model does, without an app on the other end.
@MainActor
final class FakeInspector: LanternInspector {
    var sessions: [FakeSession]
    var rules: [String: [MockRule]] = [:]
    var devices: [VirtualDevice] = []
    private(set) var relaunched: [(appID: String, deviceID: String)] = []

    init(sessions: [FakeSession] = [FakeSession()]) {
        self.sessions = sessions
    }

    var inspectedSessions: [any InspectedSession] { sessions }

    func mockRules(forApp appID: String) -> [MockRule] {
        rules[appID] ?? []
    }

    /// Checks like the Mac app's `MockStore.saveChecked`, reduced to what tests need.
    func saveMockRule(_ rule: MockRule, forApp appID: String) throws -> MockRule {
        guard !rule.urlPattern.isEmpty else { throw FakeError("The URL pattern is empty.") }
        var list = rules[appID] ?? []
        if let index = list.firstIndex(where: { $0.id == rule.id }) {
            list[index] = rule
        } else {
            list.append(rule)
        }
        rules[appID] = list
        return rule
    }

    func deleteMockRules(_ ids: Set<UUID>, forApp appID: String) {
        rules[appID]?.removeAll { ids.contains($0.id) }
    }

    func virtualDevices() async throws -> [VirtualDevice] {
        devices
    }

    func relaunchWithLantern(appID: String, deviceID: String) async throws -> (any InspectedSession)? {
        relaunched.append((appID, deviceID))
        return sessions.first { $0.info?.bundleID == appID }
    }
}

struct FakeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

@MainActor
final class FakeSession: InspectedSession {
    let id: UUID
    var info: AppInfo?
    var state: InspectedSessionState = .connected
    var connectedSince: Date? = Date(timeIntervalSince1970: 1_700_000_000)
    var transport = "local"
    var isDemo = false
    var transactions: [HTTPTransaction] = []
    var logEntries: [LogEntry] = []
    var lastPushStatus: PushStatus?
    var canSendPush = true

    var defaults: [String?: [DefaultsEntry]] = [nil: []]
    var files: [String: Data] = [:]
    private(set) var pushes: [String] = []
    /// Set to make device round trips wait until cancelled, like an app paused in the debugger.
    var hangs = false

    init(appName: String = "Brew", bundleID: String = "coffee.brew", id: UUID = UUID()) {
        self.id = id
        self.info = AppInfo(
            sessionID: id, appName: appName, bundleID: bundleID, appVersion: "2.4.0", buildNumber: "318",
            deviceName: "iPhone 17 Pro", deviceModel: "iPhone18,1", systemName: "iOS", systemVersion: "26.1",
            isSimulator: true, launchDate: Date(timeIntervalSince1970: 1_700_000_000), sandboxPath: "/sandbox",
            sdkVersion: "0.5.0", protocolVersion: 1, plugins: [.defaults, .network, .logs, .files, .push], icon: nil,
            simulatorUDID: "SIM-1", capabilities: [AppCapability.responseMocks]
        )
    }

    private func roundTrip() async throws {
        guard state == .connected else { throw FakeError("\(info?.appName ?? "The app") isn't connected.") }
        if hangs {
            try await Task.sleep(for: .seconds(3_600))
        }
    }

    func fetchDefaults(suite: String?) async throws -> DefaultsSnapshot {
        try await roundTrip()
        let suites = defaults.keys.compactMap { $0 }.sorted()
        return DefaultsSnapshot(suite: suite, entries: defaults[suite] ?? [], availableSuites: suites)
    }

    func writeDefault(_ key: String, to value: PlistValue, suite: String?) async throws -> DefaultsSnapshot {
        try await roundTrip()
        var entries = defaults[suite] ?? []
        entries.removeAll { $0.key == key }
        entries.append(DefaultsEntry(key: key, value: value))
        defaults[suite] = entries
        return try await fetchDefaults(suite: suite)
    }

    func deleteDefault(_ key: String, suite: String?) async throws -> Bool {
        try await roundTrip()
        let existed = defaults[suite]?.contains { $0.key == key } ?? false
        defaults[suite]?.removeAll { $0.key == key }
        return existed
    }

    func clearNetworkHistory() async throws {
        try await roundTrip()
        transactions = []
    }

    func clearLogHistory() async throws {
        try await roundTrip()
        logEntries = []
    }

    func listDirectory(_ path: String) async throws -> DirectoryListing {
        try await roundTrip()
        let prefix = path.isEmpty ? "" : path + "/"
        let names = Set(files.keys.filter { $0.hasPrefix(prefix) }.map { $0.dropFirst(prefix.count).split(separator: "/")[0] })
        let items = names.sorted().map { name -> FileItem in
            let itemPath = prefix + name
            let data = files[itemPath]
            return FileItem(name: String(name), path: itemPath, isDirectory: data == nil, size: Int64(data?.count ?? 0), modified: nil, childCount: nil)
        }
        return DirectoryListing(path: path, items: items)
    }

    func readFile(_ path: String) async throws -> FileContents {
        try await roundTrip()
        guard let data = files[path] else { throw FakeError("The file “\(path)” couldn’t be opened.") }
        return FileContents(path: path, data: data, totalSize: Int64(data.count))
    }

    func removeFile(_ path: String) async throws {
        try await roundTrip()
        guard files.removeValue(forKey: path) != nil else { throw FakeError("“\(path)” doesn’t exist.") }
    }

    func fetchPushStatus() async throws -> PushStatus {
        try await roundTrip()
        return lastPushStatus ?? Self.status(delivered: [])
    }

    func deliverPush(_ payload: String) async throws {
        guard let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any], object["aps"] is [String: Any] else {
            throw FakeError("Missing the \"aps\" dictionary")
        }
        pushes.append(payload)
    }

    func clearDeliveredNotificationsAndWait() async throws -> PushStatus {
        try await roundTrip()
        lastPushStatus = Self.status(delivered: [])
        return lastPushStatus!
    }

    static func status(delivered: [DeliveredNotification]) -> PushStatus {
        PushStatus(
            authorization: .authorized, alertsEnabled: true, badgesEnabled: true, soundsEnabled: false,
            isRegisteredForRemoteNotifications: false, delivered: delivered
        )
    }
}
