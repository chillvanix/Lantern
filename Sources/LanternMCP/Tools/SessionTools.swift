//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Which apps Lantern sees, and an overview of one.
enum SessionTools {
    static let all = [listSessions, getOverview]

    static let listSessions = Tool(
        name: "list_sessions",
        title: "List sessions",
        description: """
            Lists the apps Lantern is inspecting: connected ones first, then recent ones that \
            disconnected (their recorded requests and logs stay readable). Start here: other tools \
            take a session_id from this list.
            """,
        inputSchema: Schema.object(),
        annotations: .readOnly
    ) { call in
        let sessions = call.inspector.inspectedSessions
        let connected = sessions.filter { !$0.state.isDisconnected }
        let recent = sessions.filter(\.state.isDisconnected)
        return ["sessions": .array((connected + recent).map(summary))]
    }

    static let getOverview = Tool(
        name: "get_overview",
        title: "Session overview",
        description: """
            The app, device and connection of one session, which inspectors it enabled, and \
            counts of what was recorded (requests, failures, log errors, mock rules).
            """,
        inputSchema: Schema.object(["session_id": Schema.sessionID]),
        annotations: .readOnly
    ) { call in
        let session = try call.session()
        let info = session.info
        let transactions = session.transactions
        let mocks = info.map { call.inspector.mockRules(forApp: $0.bundleID) } ?? []
        return [
            "session": summary(session),
            "app_build": .init(info?.buildNumber),
            "device_model": .init(info?.deviceModel),
            "sdk_version": .init(info?.sdkVersion),
            "is_injected": .init(info?.isInjected ?? false),
            "locale": .init(info?.locale),
            "time_zone": .init(info?.timeZone),
            "sandbox_path": .init(info?.sandboxPath),
            "inspectors": .init(info?.plugins.map(\.rawValue) ?? []),
            "capabilities": .init(info?.capabilities ?? []),
            "counts": [
                "requests": .integer(transactions.count),
                "failed_requests": .integer(transactions.count(where: \.isFailure)),
                "pending_requests": .integer(transactions.count { $0.state == .pending }),
                "log_entries": .integer(session.logEntries.count),
                "error_log_entries": .integer(session.logEntries.count { $0.level >= .error }),
                "mock_rules": .integer(mocks.count),
                "enabled_mock_rules": .integer(mocks.count(where: \.isEnabled)),
            ],
        ]
    }

    /// The fields every session listing shares.
    @MainActor static func summary(_ session: any InspectedSession) -> JSONValue {
        let info = session.info
        let (state, reason): (String, String?) = switch session.state {
        case .connecting: ("connecting", nil)
        case .connected: ("connected", nil)
        case .disconnected(let reason): ("disconnected", reason)
        }
        return [
            "session_id": .init(session.id),
            "state": .string(state),
            "disconnect_reason": .init(reason),
            "app_name": .init(info?.appName),
            "app_id": .init(info?.bundleID),
            "app_version": .init(info?.appVersion),
            "platform": .init(info.map(platform)),
            "system_version": .init(info?.systemVersion),
            "device_name": .init(info?.deviceName),
            "is_virtual_device": .init(info?.isSimulator),
            "virtual_device_id": .init(info?.simulatorUDID),
            "adb_serial": .init(session.adbSerial),
            "transport": .string(session.transport),
            "is_demo": .bool(session.isDemo),
            "launched_at": .init(info?.launchDate),
            "connected_since": .init(session.connectedSince),
        ]
    }

    /// "iOS" → "ios", "iPadOS" → "ipados", "Android" → "android".
    static func platform(_ info: AppInfo) -> String {
        info.systemName.lowercased().filter { !$0.isWhitespace }
    }
}
