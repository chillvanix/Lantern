//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

/// A place where a Lantern app may be listening, as one discovery source names it.
///
/// A route identifies a *listening endpoint*, not an app: the app behind it is only known
/// once it says hello. Two scans that find the same route mean the same endpoint, which is
/// how the host avoids opening a second connection to an app it already talks to.
public enum AppRoute: Hashable, Sendable {
    /// A loopback port on this Mac: Simulator apps and Mac apps (docs/protocol.md §2.1).
    case loopback(port: UInt16)
    /// A loopback port on a cabled iOS device, reached through usbmuxd (§2.2).
    case usb(deviceID: Int, port: UInt16)
    /// An Android app's abstract socket on a device or emulator, reached with `adb forward` (§2.3).
    case adb(serial: String, socketName: String)

    /// The source that finds routes of this kind.
    public var source: DiscoverySourceKind {
        switch self {
        case .loopback: .loopback
        case .usb: .usb
        case .adb: .android
        }
    }
}

/// The kinds of places the host looks for apps, one per ``DiscoverySource``.
public enum DiscoverySourceKind: Hashable, Sendable, CaseIterable {
    case loopback
    case usb
    case android
}
