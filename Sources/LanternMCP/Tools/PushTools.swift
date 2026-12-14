//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Push notifications: the app's permission state and Notification Center, and delivering
/// test pushes through the platform's real path (on Apple: `simctl push` to a Simulator).
enum PushTools {
    static let all = [status, send, clearDelivered]

    /// Delivered notifications returned at most.
    static let deliveredLimit = 50

    static let status = Tool(
        name: "push_status",
        title: "Push status",
        description: """
            The app's notification permission and what is in its Notification Center now, newest \
            first. Asks the app when it is connected; otherwise returns the last state it reported.
            """,
        inputSchema: Schema.object(["session_id": Schema.sessionID]),
        annotations: .readOnly
    ) { call in
        let session = try call.session()
        if session.state == .connected {
            return describe(try await session.fetchPushStatus(), session: session, isLive: true)
        }
        guard let status = session.lastPushStatus else {
            throw ToolError("\(session.displayName) never reported its notification state and isn't connected now.")
        }
        return describe(status, session: session, isLive: false)
    }

    static let send = Tool(
        name: "push_send",
        title: "Send a push",
        description: """
            Delivers a push notification to the app, checked like Lantern's editor does: a JSON object \
            with an "aps" dictionary (APNs format), e.g. {"aps": {"alert": {"title": "Hi", "body": "There"}}}. \
            Simulator apps only for now; works while the app isn't running (a tap launches it).
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "payload": Schema.anyOf(["object", "string"], "The payload, as a JSON object or as JSON text."),
        ], required: ["payload"]),
        annotations: .additive(idempotent: false)
    ) { call in
        let session = try call.session()
        guard session.canSendPush else {
            throw ToolError("Lantern can send pushes to Simulator apps only for now; \(session.displayName) isn't one.")
        }
        let payload: String
        switch call.arguments.value("payload") {
        case .string(let text)?: payload = text
        case .object(let object)?: payload = JSONValue.object(object).jsonString()
        case let other: throw ToolError("`payload` must be a JSON object or JSON text, not \(other?.typeName ?? "missing").")
        }
        try await session.deliverPush(payload)
        return ["delivered": true, "payload_bytes": .integer(payload.utf8.count)]
    }

    static let clearDelivered = Tool(
        name: "push_clear_delivered",
        title: "Clear delivered notifications",
        description: "Removes all of the app's notifications from Notification Center and returns the new status. The app must be connected.",
        inputSchema: Schema.object(["session_id": Schema.sessionID]),
        annotations: .destructive(idempotent: true)
    ) { call in
        let session = try call.session()
        return describe(try await session.clearDeliveredNotificationsAndWait(), session: session, isLive: true)
    }

    // MARK: - Output

    @MainActor private static func describe(_ status: PushStatus, session: any InspectedSession, isLive: Bool) -> JSONValue {
        [
            "authorization": .string(status.authorization.rawValue),
            "alerts_enabled": .bool(status.alertsEnabled),
            "badges_enabled": .bool(status.badgesEnabled),
            "sounds_enabled": .bool(status.soundsEnabled),
            "registered_for_remote_notifications": .bool(status.isRegisteredForRemoteNotifications),
            "can_send": .bool(session.canSendPush),
            "is_live": .bool(isLive),
            "delivered_count": .integer(status.delivered.count),
            "delivered": .array(status.delivered.prefix(deliveredLimit).map(notification)),
        ]
    }

    private static func notification(_ notification: DeliveredNotification) -> JSONValue {
        let userInfo = notification.userInfoJSON.flatMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
        return [
            "id": .string(notification.id),
            "date": .init(notification.date),
            "title": .string(notification.title),
            "subtitle": .string(notification.subtitle),
            "body": .string(notification.body),
            "category": .string(notification.categoryIdentifier),
            "thread_id": .string(notification.threadIdentifier),
            "is_remote": .bool(notification.isRemote),
            "user_info": userInfo ?? .null,
        ]
    }
}
