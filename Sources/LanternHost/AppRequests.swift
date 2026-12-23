//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Why a request to the app didn't get an answer.
public enum SessionError: LocalizedError, Equatable {
    case disconnected(appName: String)
    case tooLarge(limit: Int)
    case timedOut(appName: String)
    /// A delete wasn't confirmed in time: it may have happened, may still happen, or not.
    case deleteUnconfirmed(appName: String, path: String)
    /// The app answered with an error of its own (a file it couldn't read, say).
    case refused(String)

    public var errorDescription: String? {
        switch self {
        case .disconnected(let appName):
            "\(appName) isn't connected. What it recorded can still be read; changes need the app running with Lantern."
        case .tooLarge(let limit):
            "That change is too large to send to the app (limit \(ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)))."
        case .timedOut(let appName):
            "\(appName) didn't answer in time. It may be paused in the debugger or busy; try again."
        case .deleteUnconfirmed(let appName, let path):
            // Not "try again": the app may still be deleting, and a retry could remove what
            // replaced the item.
            "\(appName) didn't confirm the delete in time, so whether \(path) is gone is unknown. "
                + "List its folder (files_list) to check before deleting again."
        case .refused(let message):
            message
        }
    }
}

extension Envelope {
    /// Encodes a host message, refusing one the app would drop the connection over.
    public init<C: Channel>(checked channel: C.Type, host message: C.HostMessage) throws {
        try self.init(channel, host: message)
        guard body.count < WireFrame.maximumHostMessageLength - 1_024 else {
            throw SessionError.tooLarge(limit: WireFrame.maximumHostMessageLength)
        }
    }
}

/// A live (or recently live) connection to one inspected app, which host code can send
/// requests over and wait for their answers.
///
/// The Mac app's `Session` is one; the tests use an in-memory app. Conforming types supply
/// the plumbing below, and get every request in the extension.
@MainActor
public protocol AppConnection: AnyObject {
    /// Names the app in errors.
    var appName: String { get }
    /// Whether a message sent now reaches an app.
    var isReachable: Bool { get }
    /// Waiting requests. The connection must offer every device message to
    /// ``ReplyRouter/deliver(_:)`` before anything else sees it, and call
    /// ``ReplyRouter/failAll(with:)`` when the app disconnects.
    var replies: ReplyRouter { get }
    /// Sends an encoded host message to the app.
    func deliver(_ envelope: Envelope)
}

// MARK: - Requests

/// Intents that wait for the app's answer. The window doesn't need them (it shows whatever
/// state arrives); callers that act on the answer do, such as the MCP server.
extension AppConnection {
    /// Sends `message` and returns the device message `answer` picks out (`nil` from
    /// `answer` means "not this one, keep waiting"). Ten seconds is long for a running app
    /// and short enough that an agent isn't left hanging on one paused in the debugger.
    public func request<C: Channel, Reply: Sendable>(
        _ channel: C.Type,
        _ message: C.HostMessage,
        delivery: ReplyRouter.Delivery = .shared,
        timeout: Duration = .seconds(10),
        answer: @escaping (C.DeviceMessage) throws -> Reply?
    ) async throws -> Reply {
        guard isReachable else { throw SessionError.disconnected(appName: appName) }
        let envelope = try Envelope(checked: channel, host: message)
        try Task.checkCancellation() // A cancelled delete must not be sent after all.
        do {
            return try await replies.expect(channel, delivery: delivery, within: timeout, after: { deliver(envelope) }, answer: answer)
        } catch is ReplyRouter.Timeout {
            throw SessionError.timedOut(appName: appName)
        }
    }

    // MARK: Defaults

    /// A snapshot of one suite (`nil` is `UserDefaults.standard`), without changing the
    /// suite the window shows.
    public func fetchDefaults(suite: String?) async throws -> DefaultsSnapshot {
        try await request(DefaultsChannel.self, .fetch(suite: suite)) { message in
            guard case .snapshot(let snapshot) = message, snapshot.suite == suite else { return nil }
            return snapshot
        }
    }

    /// Writes a value and returns the suite once the app reports it changed.
    ///
    /// The app has no reply to a write, so the confirmation is the next snapshot that holds
    /// the value. "Holds" means equivalent rather than equal: a date comes back from the
    /// app shifted below the wire's millisecond resolution (``PlistValue/isEquivalent(to:)``).
    public func writeDefault(_ key: String, to value: PlistValue, suite: String?) async throws -> DefaultsSnapshot {
        // Fetching first also makes the app report this suite's changes (it only reports
        // suites someone asked for), and skips a write that would change nothing.
        let current = try await fetchDefaults(suite: suite)
        guard !current.contains(key, equivalentTo: value) else { return current }
        return try await request(DefaultsChannel.self, .set(key: key, value: value, suite: suite)) { message in
            guard case .snapshot(let snapshot) = message, snapshot.suite == suite,
                  snapshot.contains(key, equivalentTo: value) else { return nil }
            return snapshot
        }
    }

    /// Removes a key, returning once the app reports it gone. Returns whether it was set.
    public func deleteDefault(_ key: String, suite: String?) async throws -> Bool {
        let current = try await fetchDefaults(suite: suite)
        guard current.entries.contains(where: { $0.key == key }) else { return false }
        return try await request(DefaultsChannel.self, .remove(key: key, suite: suite)) { message in
            guard case .snapshot(let snapshot) = message, snapshot.suite == suite,
                  !snapshot.entries.contains(where: { $0.key == key }) else { return nil }
            return true
        }
    }

    // MARK: Network and logs

    public func clearNetworkHistory() async throws {
        try await request(NetworkChannel.self, .clear) { message in
            if case .cleared = message { () } else { nil }
        }
    }

    public func clearLogHistory() async throws {
        try await request(LogsChannel.self, .clear) { message in
            if case .cleared = message { () } else { nil }
        }
    }

    // MARK: Files

    // Paths are normalised before they are sent (``sandboxPath(_:)``), so the app is asked
    // for the path it reports back and the answer can be matched by it.

    public func listDirectory(_ path: String) async throws -> DirectoryListing {
        let path = Self.sandboxPath(path)
        return try await request(FilesChannel.self, .list(path: path), delivery: .exclusive) { message in
            switch message {
            case .listing(let listing) where listing.path == path: return listing
            case .failure(path, let reason): throw SessionError.refused(reason)
            default: return nil
            }
        }
    }

    /// Part of a file: its first 8 MB (the app's preview limit), or up to 4 MB from `offset` on.
    ///
    /// The answer has to name the path asked for, or a file the window is reading at the same
    /// moment would be returned as this one.
    public func readFile(_ path: String, from offset: Int64 = 0) async throws -> FileContents {
        let path = Self.sandboxPath(path)
        guard offset == 0 else {
            return try await request(FilesChannel.self, .readChunk(path: path, offset: offset), delivery: .exclusive) { message in
                switch message {
                case .chunk(let chunk) where chunk.path == path && chunk.offset == offset:
                    return FileContents(path: path, data: chunk.data, totalSize: chunk.totalSize)
                case .failure(path, let reason): throw SessionError.refused(reason)
                default: return nil
                }
            }
        }
        return try await request(FilesChannel.self, .read(path: path), delivery: .exclusive) { message in
            switch message {
            case .contents(let contents) where contents.path == path: return contents
            case .failure(path, let reason): throw SessionError.refused(reason)
            default: return nil
            }
        }
    }

    /// Deletes a file or folder and returns its parent's new listing, which is how the app
    /// confirms a delete.
    ///
    /// Waits a minute rather than the usual ten seconds: deleting a large folder takes the
    /// app a while, and when the wait runs out the outcome is unknown (the delete may still
    /// finish), which is worth avoiding. Throws ``SessionError/deleteUnconfirmed(appName:path:)``
    /// then.
    public func removeItem(at path: String, timeout: Duration = .seconds(60)) async throws -> DirectoryListing {
        let path = Self.sandboxPath(path)
        let parent = path.split(separator: "/").dropLast().joined(separator: "/")
        do {
            return try await request(FilesChannel.self, .delete(path: path), delivery: .exclusive, timeout: timeout) { message in
                switch message {
                // Someone may be opening that folder just now: a listing that still has the item
                // is the answer to them, not to the delete.
                case .listing(let listing) where listing.path == parent && !listing.items.contains { $0.path == path }: return listing
                case .failure(path, let reason): throw SessionError.refused(reason)
                default: return nil
                }
            }
        } catch SessionError.timedOut {
            throw SessionError.deleteUnconfirmed(appName: appName, path: path)
        }
    }

    /// A sandbox path the way the app writes it: no leading `/` or `./`, no empty or `.`
    /// segments. `/Documents//./a.txt` is `Documents/a.txt`; `..` is left for the app to
    /// refuse.
    public static func sandboxPath(_ path: String) -> String {
        path.split(separator: "/", omittingEmptySubsequences: true)
            .filter { $0 != "." }
            .joined(separator: "/")
    }

    // MARK: Push

    /// Asks the app for its notification permission and Notification Center contents.
    public func fetchPushStatus() async throws -> PushStatus {
        try await request(PushChannel.self, .refresh) { message in
            if case .status(let status) = message { status } else { nil }
        }
    }

    public func clearDeliveredNotificationsAndWait() async throws -> PushStatus {
        let started = Date.now
        return try await request(PushChannel.self, .clearDelivered) { message in
            // A status sent before the clear still has the old notifications; one delivered
            // meanwhile is fine.
            guard case .status(let status) = message, status.delivered.allSatisfy({ $0.date >= started }) else { return nil }
            return status
        }
    }
}
