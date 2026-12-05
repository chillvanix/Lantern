//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Inspecting iOS apps without the SDK: on a Simulator Lantern can relaunch any installed app
/// with its inspector inside. ``AndroidTools`` does the same for Android apps.
enum SimulatorTools {
    static let all = [listApps, relaunch]

    static let listApps = Tool(
        name: "simulator_apps_list",
        title: "List Simulator apps",
        description: """
            Running iOS Simulators and the apps installed on them, with the session of any that \
            Lantern is already inspecting. For Android devices and emulators, see android_apps_list.
            """,
        inputSchema: Schema.object(),
        annotations: .readOnly
    ) { call in
        let devices = try await call.inspector.virtualDevices()
        let live = call.inspector.inspectedSessions.filter { $0.state == .connected }
        return ["simulators": .array(devices.map { device in
            [
                "simulator_id": .string(device.id),
                "name": .string(device.name),
                "system": .string(device.system),
                "apps": .array(device.apps.map { app in
                    let session = live.first { $0.info?.bundleID == app.id && $0.info?.simulatorUDID == device.id }
                    return ["app_id": .string(app.id), "name": .string(app.name), "live_session_id": .init(session?.id)]
                }),
            ]
        })]
    }

    static let relaunch = Tool(
        name: "simulator_relaunch_with_lantern",
        title: "Relaunch with Lantern",
        description: """
            Quits an app on an iOS Simulator and launches it again with Lantern inside, so \
            it can be inspected without the SDK. Returns its new session once it connects. Unsaved \
            state in the running app is lost, and a debugger attached to it is detached.
            """,
        inputSchema: Schema.object([
            "app_id": Schema.string("App id from simulator_apps_list."),
            "simulator_id": Schema.string("Simulator id from simulator_apps_list. Optional when exactly one is running."),
        ], required: ["app_id"]),
        annotations: .destructive(idempotent: false)
    ) { call in
        let appID = try call.arguments.requiredString("app_id")
        let deviceID = try await simulatorID(call)
        let session = try await call.inspector.relaunchWithLantern(appID: appID, deviceID: deviceID)
        return [
            "app_id": .string(appID),
            "simulator_id": .string(deviceID),
            "session": session.map(SessionTools.summary) ?? .null,
            "note": .init(session == nil ? "The app launched but hasn't connected yet; call list_sessions in a few seconds." : nil),
        ]
    }

    @MainActor private static func simulatorID(_ call: ToolCall) async throws -> String {
        if let id = try call.arguments.string("simulator_id") { return id }
        let devices = try await call.inspector.virtualDevices()
        guard devices.count == 1 else {
            throw ToolError(devices.isEmpty
                ? "No Simulator is running. Boot one first (Simulator.app or xcrun simctl boot)."
                : "\(devices.count) Simulators are running; pass simulator_id (see simulator_apps_list).")
        }
        return devices[0].id
    }
}
