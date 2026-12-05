//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

extension AppInfo {
    /// A hello as an app would send it; each test changes what it is about.
    static func fixture(
        bundleID: String = "dev.lantern.tests.brew",
        platform: Platform = .iOS,
        isSimulator: Bool = true,
        simulatorUDID: String? = nil,
        capabilities: [String] = [AppCapability.responseMocks]
    ) -> AppInfo {
        AppInfo(
            sessionID: UUID(), appName: "Brew", bundleID: bundleID, appVersion: "1.0", buildNumber: "1",
            deviceName: platform == .android ? "Pixel 9" : "iPhone 17", deviceModel: "model",
            systemName: platform == .android ? "Android" : "iOS", systemVersion: platform == .android ? "16 (API 36)" : "26.0",
            isSimulator: isSimulator, launchDate: .now, sandboxPath: "/tmp/brew", sdkVersion: "0.6.0",
            protocolVersion: LanternService.protocolVersion, plugins: [.defaults, .network, .logs, .files, .push], icon: nil,
            simulatorUDID: simulatorUDID, capabilities: capabilities, platform: platform
        )
    }
}

/// Waits until `condition` holds, checking every few milliseconds; `false` if it never did.
/// For state that arrives over a connection, where there is nothing to await directly.
@MainActor
func eventually(within limit: Duration = .seconds(10), _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + limit
    while await !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return true
}

/// Gives work the code under test started in the background (a connection being opened)
/// time to happen, before checking that it did *not*.
@MainActor
func settle() async {
    try? await Task.sleep(for: .milliseconds(300))
}
