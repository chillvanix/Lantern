//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// What a tool runs with: its arguments and the host it inspects, plus the lookups most
/// tools start with.
@MainActor
public struct ToolCall {
    public let arguments: ToolArguments
    public let inspector: any LanternInspector

    public init(arguments: ToolArguments, inspector: any LanternInspector) {
        self.arguments = arguments
        self.inspector = inspector
    }

    /// The session named by `session_id`, or the only connected one when it's omitted.
    func session() throws -> any InspectedSession {
        let sessions = inspector.inspectedSessions
        if let id = try arguments.uuid("session_id") {
            guard let session = sessions.first(where: { $0.id == id }) else {
                throw ToolError("There is no session \(id.uuidString). Call list_sessions for the current ids.")
            }
            return session
        }
        let connected = sessions.filter { $0.state == .connected }
        switch connected.count {
        case 1:
            return connected[0]
        case 0:
            let recent = sessions.isEmpty ? "" : " To read what a disconnected app recorded, pass its session_id (see list_sessions)."
            throw ToolError("No app is connected to Lantern. Run one with the Lantern SDK, or use simulator_relaunch_with_lantern.\(recent)")
        default:
            let names = connected.map { "\($0.id.uuidString) (\($0.displayName))" }.joined(separator: ", ")
            throw ToolError("\(connected.count) apps are connected; pass session_id, one of: \(names).")
        }
    }

    /// The app named by `app_id`, or the app of the session ``session()`` picks.
    func appID() throws -> String {
        if let appID = try arguments.string("app_id") {
            guard !appID.isEmpty else { throw ToolError("`app_id` can't be empty.") }
            return appID
        }
        guard let appID = try session().info?.bundleID, !appID.isEmpty else {
            throw ToolError("That session hasn't told Lantern its app id yet; pass app_id.")
        }
        return appID
    }
}

extension InspectedSession {
    /// "Brew on iPhone 17 Pro", for messages.
    var displayName: String {
        guard let info else { return "an app that is still connecting" }
        return "\(info.appName) on \(info.deviceName)"
    }
}
