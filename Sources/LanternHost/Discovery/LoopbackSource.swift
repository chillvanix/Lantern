//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternKit
import Network

/// Simulator apps and Mac apps: they share this Mac's loopback interface and listen on the
/// first free port of ``LanternService/localPorts`` (docs/protocol.md §2.1).
public final class LoopbackSource: DiscoverySource {
    public let kind = DiscoverySourceKind.loopback
    private let ports: ClosedRange<UInt16>

    public init(ports: ClosedRange<UInt16> = LanternService.localPorts) {
        self.ports = ports
    }

    public func scan(skipping linked: Set<AppRoute>) async -> DiscoveryReport {
        // A quiet BSD connect per port first; a real connection only where something listens.
        let listening = ports
            .filter { !linked.contains(.loopback(port: $0)) }
            .filter(LoopbackProbe.isListening)
        return DiscoveryReport(listening: Set(listening.map { .loopback(port: $0) }))
    }

    public func connection(to route: AppRoute) async throws -> WireConnection {
        guard case .loopback(let port) = route, let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw DiscoveryError.foreignRoute(route)
        }
        return WireConnection(to: .hostPort(host: .ipv4(.loopback), port: nwPort))
    }
}

/// Why a ``DiscoverySource`` couldn't open a connection.
public enum DiscoveryError: Error, Equatable {
    /// The route belongs to another source: a programming error in the caller.
    case foreignRoute(AppRoute)
    /// The route's device or app is gone since the scan that reported it.
    case routeGone(AppRoute)
    /// The source was released (the host is quitting) and opens no more connections.
    case released
}
