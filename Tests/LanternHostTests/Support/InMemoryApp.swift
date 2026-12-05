//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit

/// An inspected app on the other end of an ``AppConnection``, in memory.
///
/// Messages cross as encoded envelopes both ways, so they go through the same JSON coding as
/// on the wire (that is what shifts a date's last bits). Answers arrive asynchronously, as
/// from a real app, and are routed the way the Mac app's `Session` routes them: to the
/// waiting requests first, then to "the window" (``windowMessages``) unless a request kept one.
@MainActor
final class InMemoryApp: AppConnection {
    let appName = "Brew"
    var isReachable = true
    let replies = ReplyRouter()

    /// Set to leave every message unanswered, like an app paused in the debugger.
    var isSilent = false
    /// Values by suite (`nil` is `.standard`).
    var defaults: [String?: [String: PlistValue]] = [nil: [:]]
    /// Kinds the app's preference store refuses with `failure`, as an Android app refuses a
    /// date (docs/protocol.md §10.2).
    var unstorableKinds: Set<PlistValue.Kind> = []
    var files: [String: Data] = [:]
    var deliveredNotifications = 2

    /// Every host message the app received, decoded.
    private(set) var received: [Envelope] = []
    /// Device messages the window would have seen.
    private(set) var windowMessages: [Envelope] = []

    func deliver(_ envelope: Envelope) {
        received.append(envelope)
        guard !isSilent, let reply = try? answer(to: envelope) else { return }
        Task { @MainActor in self.receive(reply) }
    }

    /// The host side of `Session.receive`.
    private func receive(_ envelope: Envelope) {
        if replies.deliver(envelope) { return }
        windowMessages.append(envelope)
    }

    /// How many host messages of one plugin were sent, e.g. to tell a skipped write.
    func receivedCount(of plugin: PluginID) -> Int {
        received.filter { $0.plugin == plugin }.count
    }

    // MARK: - The app's side

    private func answer(to envelope: Envelope) throws -> Envelope? {
        switch envelope.plugin {
        case .defaults:
            return try answerDefaults(envelope.hostMessage(of: DefaultsChannel.self))
        case .network:
            return try Envelope(NetworkChannel.self, device: .cleared)
        case .logs:
            return try Envelope(LogsChannel.self, device: .cleared)
        case .files:
            return try answerFiles(envelope.hostMessage(of: FilesChannel.self))
        case .push:
            if case .clearDelivered = try envelope.hostMessage(of: PushChannel.self) { deliveredNotifications = 0 }
            return try Envelope(PushChannel.self, device: .status(pushStatus))
        default:
            return nil
        }
    }

    private func answerDefaults(_ message: DefaultsChannel.HostMessage) throws -> Envelope {
        let suite: String?
        switch message {
        case .fetch(let fetched):
            suite = fetched
        case .set(let key, let value, let written):
            if unstorableKinds.contains(value.kind) {
                let refusal = "This store can't hold a \(value.kind.title) value."
                return try Envelope(DefaultsChannel.self, device: .failure(key: key, suite: written, message: refusal))
            }
            suite = written
            defaults[written, default: [:]][key] = value
        case .remove(let key, let written):
            suite = written
            defaults[written]?[key] = nil
        }
        let entries = (defaults[suite] ?? [:]).map { DefaultsEntry(key: $0.key, value: $0.value) }.sorted { $0.key < $1.key }
        let snapshot = DefaultsSnapshot(suite: suite, entries: entries, availableSuites: [])
        return try Envelope(DefaultsChannel.self, device: .snapshot(snapshot))
    }

    private func answerFiles(_ message: FilesChannel.HostMessage) throws -> Envelope? {
        switch message {
        case .list(let path):
            return try Envelope(FilesChannel.self, device: .listing(listing(of: path)))
        case .read(let path):
            guard let data = files[path] else { return try failure(path, "No such file.") }
            return try Envelope(FilesChannel.self, device: .contents(FileContents(path: path, data: data, totalSize: Int64(data.count))))
        case .delete(let path):
            guard files.removeValue(forKey: path) != nil else { return try failure(path, "No such file.") }
            let parent = path.split(separator: "/").dropLast().joined(separator: "/")
            return try Envelope(FilesChannel.self, device: .listing(listing(of: parent)))
        case .readChunk:
            return nil
        }
    }

    private func listing(of path: String) -> DirectoryListing {
        let prefix = path.isEmpty ? "" : path + "/"
        let items = files.keys.filter { $0.hasPrefix(prefix) }.sorted().map { itemPath in
            FileItem(
                name: String(itemPath.dropFirst(prefix.count)), path: itemPath, isDirectory: false,
                size: Int64(files[itemPath]?.count ?? 0), modified: nil, childCount: nil
            )
        }
        return DirectoryListing(path: path, items: items)
    }

    private func failure(_ path: String, _ message: String) throws -> Envelope {
        try Envelope(FilesChannel.self, device: .failure(path: path, message: message))
    }

    private var pushStatus: PushStatus {
        PushStatus(
            authorization: .authorized, alertsEnabled: true, badgesEnabled: true, soundsEnabled: true,
            isRegisteredForRemoteNotifications: false,
            delivered: (0..<deliveredNotifications).map { index in
                DeliveredNotification(
                    id: "n\(index)", date: Date(timeIntervalSince1970: 1_800_000_000), title: "Order \(index)", subtitle: "",
                    body: "Ready", categoryIdentifier: "", threadIdentifier: "", userInfoJSON: nil, isRemote: false
                )
            }
        )
    }
}
