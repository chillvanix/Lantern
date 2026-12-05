//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing

/// Every test that drives a real Android device or emulator.
///
/// They share one screen: the session test presses the SDK demo's buttons while the agent
/// test relaunches Brew NoSDK, which takes the foreground. Swift Testing runs separate
/// suites in parallel, so the device suites are nested here and run one after the other.
@MainActor
@Suite("Android device", .serialized, .enabled(if: AndroidTestDevice.serial != nil))
enum AndroidDeviceTests {}

/// The device and app named by the environment.
nonisolated enum AndroidTestDevice {
    static let serial = ProcessInfo.processInfo.environment["LANTERN_ANDROID_SERIAL"]
    static let package = ProcessInfo.processInfo.environment["LANTERN_ANDROID_PACKAGE"] ?? "dev.lantern.demo"
    static let requiresAllChannels = ProcessInfo.processInfo.environment["LANTERN_ANDROID_REQUIRE_ALL_CHANNELS"] == "1"
}
