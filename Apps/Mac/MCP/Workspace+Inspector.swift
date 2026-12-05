//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import LanternMCP

// The MCP tools reach the same model the window uses. These conformances only translate
// names; the behaviour (requests to the app, mock rules, Simulator control) is the model's.

extension Workspace: LanternInspector {
    var inspectedSessions: [any InspectedSession] { sessions }

    func mockRules(forApp appID: String) -> [MockRule] {
        mocks.rules(for: appID)
    }

    func saveMockRules(_ rules: [MockRule], forApp appID: String) throws -> [MockRule] {
        try mocks.saveChecked(rules, for: appID)
    }

    func deleteMockRules(_ ids: Set<UUID>, forApp appID: String) {
        mocks.delete(ids, for: appID)
    }

    func virtualDevices() async throws -> [VirtualDevice] {
        var devices: [VirtualDevice] = []
        for device in try await SimulatorLauncher.bootedDevices() {
            let apps = try await SimulatorLauncher.installedApps(on: device.udid)
            devices.append(VirtualDevice(
                id: device.udid, name: device.name, system: device.system,
                apps: apps.map { VirtualDevice.App(id: $0.bundleID, name: $0.name) }
            ))
        }
        return devices
    }

    func relaunchWithLantern(appID: String, deviceID: String) async throws -> (any InspectedSession)? {
        let launched = Date.now
        try await relaunchWithLantern(appID, on: deviceID)
        return await connectedSession(bundleID: appID, on: .simulator(udid: deviceID), after: launched)
    }
}

extension Session: InspectedSession {
    var state: InspectedSessionState {
        switch status {
        case .connecting: .connecting
        case .connected: .connected
        case .disconnected(let reason): .disconnected(reason: reason)
        }
    }

    var transport: String {
        if isDemo { return "demo" }
        return switch route {
        case .usb: "usb"
        case .adb: "adb"
        case .loopback, nil: "local"
        }
    }

    var transactions: [HTTPTransaction] { network.transactions }
    var logEntries: [LogEntry] { logs.entries }
    var lastPushStatus: PushStatus? { push.status }

    func deliverPush(_ payload: String) async throws -> String? {
        let result = await push.outcome(of: sendPush(payload))
        if case .failed(let reason) = result { throw SessionError.refused(reason) }
        if case .delivered(let detail) = result { return detail }
        return nil
    }
}
