//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternKit

/// Facts about an app that the window words differently per platform.
extension AppInfo {
    private var isMac: Bool { platform == .macOS || systemName == "macOS" }

    /// Whether the app's sandbox is a folder on this Mac, so Finder can show it: a
    /// Simulator app's is. An Android emulator keeps its storage inside its own disk image.
    var sandboxIsOnThisMac: Bool { isSimulator && platform != .android }

    /// "Simulator", "Emulator", "Mac" or "Physical device".
    var deviceKind: String {
        if isSimulator { return (platform ?? .iOS).virtualDeviceName }
        return isMac ? "Mac" : "Physical device"
    }

    var deviceSymbol: String {
        if isMac { return "laptopcomputer" }
        return platform == .android ? "smartphone" : "iphone"
    }
}
