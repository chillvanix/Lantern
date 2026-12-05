//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternKit

/// iOS devices on a cable: usbmuxd lists them and tunnels to the same loopback ports the
/// Simulator uses, on the device's side (docs/protocol.md §2.2).
public final class USBMuxSource: DiscoverySource {
    public let kind = DiscoverySourceKind.usb
    private let ports: ClosedRange<UInt16>

    public init(ports: ClosedRange<UInt16> = LanternService.localPorts) {
        self.ports = ports
    }

    public func scan(skipping linked: Set<AppRoute>) async -> DiscoveryReport {
        // Wi-Fi-synced devices are listed too, but only a cable reaches a loopback port.
        let devices = ((try? USBMux.listDevices()) ?? []).filter(\.isUSB)
        var listening: Set<AppRoute> = []
        for device in devices {
            for port in ports where !linked.contains(.usb(deviceID: device.id, port: port)) {
                if USBMux.isListening(deviceID: device.id, port: port) {
                    listening.insert(.usb(deviceID: device.id, port: port))
                }
            }
        }
        return DiscoveryReport(listening: listening, devices: devices.map(\.serialNumber))
    }

    public func connection(to route: AppRoute) async throws -> WireConnection {
        guard case .usb(let deviceID, let port) = route else { throw DiscoveryError.foreignRoute(route) }
        return USBMux.connection(toDevice: deviceID, port: port)
    }
}
