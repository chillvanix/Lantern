//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Inspecting Android apps without the SDK: on a device or emulator, Lantern can start any
/// debuggable app with its agent inside (docs/android-no-sdk.md), the Android counterpart of
/// ``SimulatorTools``.
enum AndroidTools {
    static let all = [listApps, relaunch]

    /// How the agent gets into the app.
    enum Mode: String, CaseIterable {
        /// Restart the app with the agent bound, so it sees every request from the start.
        case relaunch
        /// Join the running process: no restart, but OkHttp clients built earlier aren't recorded.
        case attach
    }

    static let listApps = Tool(
        name: "android_apps_list",
        title: "List Android apps",
        description: """
            Android devices and emulators that adb reaches, and the apps the user installed on each: \
            whether Lantern's agent can run in them (debuggable builds only), whether they're running, \
            and the session of any that Lantern is already inspecting.
            """,
        inputSchema: Schema.object(),
        annotations: .readOnly
    ) { call in
        let devices = try await call.inspector.androidDevices()
        let live = call.inspector.inspectedSessions.filter { $0.state == .connected }
        return ["devices": .array(devices.map { device in
            [
                "serial": .string(device.serial),
                "name": .string(device.name),
                "system": .init(device.system),
                "is_emulator": .bool(device.isEmulator),
                "apps": .array(device.apps.map { app in
                    let session = live.first { $0.info?.bundleID == app.packageName && $0.adbSerial == device.serial }
                    return [
                        "app_id": .string(app.packageName),
                        "debuggable": .bool(app.isDebuggable),
                        "running": .bool(app.isRunning),
                        "live_session_id": .init(session?.id),
                    ]
                }),
            ]
        })]
    }

    static let relaunch = Tool(
        name: "android_relaunch_with_lantern",
        title: "Start Lantern in an Android app",
        description: """
            Starts Lantern's agent in a debuggable Android app built without the SDK, so it can be \
            inspected like an app with it. mode "relaunch" (default) restarts the app with the agent, \
            losing its in-memory state; "attach" joins the running app, but OkHttp clients it built \
            before aren't recorded. Returns the new session once it connects. Needs Android 10 or newer; \
            an app that isn't debuggable is refused with the reason.
            """,
        inputSchema: Schema.object([
            "app_id": Schema.string("Package name from android_apps_list, e.g. dev.lantern.demo.nosdk."),
            "serial": Schema.string("Device serial from android_apps_list. Optional when exactly one device is connected."),
            "mode": Schema.string("How to start the agent: relaunch (default) or attach.", oneOf: Mode.allCases.map(\.rawValue)),
        ], required: ["app_id"]),
        annotations: .destructive(idempotent: false)
    ) { call in
        let appID = try call.arguments.requiredString("app_id")
        let mode = try call.arguments.choice("mode", as: Mode.self) ?? .relaunch
        let serial = try await serial(call)
        let session = try await call.inspector.startLantern(inAndroidApp: appID, serial: serial, attaching: mode == .attach)
        return [
            "app_id": .string(appID),
            "serial": .string(serial),
            "mode": .string(mode.rawValue),
            "session": session.map(SessionTools.summary) ?? .null,
            "note": .init(session == nil
                ? "The agent was started but the app hasn't connected yet; call list_sessions in a few seconds. "
                    + "An app that embeds the Lantern SDK keeps its own and isn't reconnected."
                : nil),
        ]
    }

    @MainActor private static func serial(_ call: ToolCall) async throws -> String {
        if let serial = try call.arguments.string("serial") { return serial }
        let devices = try await call.inspector.androidDevices()
        guard devices.count == 1 else {
            throw ToolError(devices.isEmpty
                ? "No Android device or emulator is connected. Start an emulator, or connect a device with USB debugging on."
                : "\(devices.count) Android devices are connected; pass serial (see android_apps_list).")
        }
        return devices[0].serial
    }
}
