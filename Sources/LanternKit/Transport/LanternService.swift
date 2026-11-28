//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Network

/// Port and protocol constants shared by the SDK and the Mac app.
public enum LanternService {
    public static let protocolVersion = 2
    public static let sdkVersion = "0.2.0"

    /// Loopback ports the SDK tries in order. Simulators share the Mac's loopback, so
    /// several apps at once each take the next free one; the Mac probes the whole range.
    public static let localPorts: ClosedRange<UInt16> = 47_210...47_229
}

public extension NWParameters {
    /// TCP with keep-alive, so the host notices a killed app within seconds.
    static func lantern() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 5
        tcp.keepaliveInterval = 2
        tcp.keepaliveCount = 3
        tcp.noDelay = true
        let parameters = NWParameters(tls: nil, tcp: tcp)
        parameters.includePeerToPeer = false
        return parameters
    }
}
