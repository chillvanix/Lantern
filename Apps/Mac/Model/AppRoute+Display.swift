//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternHost

/// How the window names the way it reaches an app.
extension AppRoute {
    var title: String {
        switch self {
        case .loopback: "This Mac"
        case .usb: "USB"
        case .adb(let serial, _): ADBDevice.isEmulator(serial: serial) ? "adb · Emulator" : "adb · USB"
        }
    }

    var symbol: String {
        switch self {
        case .loopback: "desktopcomputer"
        case .usb: "cable.connector"
        case .adb(let serial, _): ADBDevice.isEmulator(serial: serial) ? "desktopcomputer" : "cable.connector"
        }
    }

    /// The whole path, for the Overview's connection card.
    var detail: String {
        switch self {
        case .loopback(let port): "This Mac · loopback port \(port)"
        case .usb(_, let port): "USB · port \(port) on the device"
        case .adb(let serial, let socketName): "adb · \(serial) · @\(socketName)"
        }
    }
}
