//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Network

/// How an app on this Mac's loopback (in a Simulator, or a Mac app) tells Lantern it has just
/// started listening, so Lantern connects at once instead of at its next look for apps. Mock
/// rules reach an app only once Lantern has connected, so this decides how many of its launch
/// requests can be mocked.
///
/// A ring is a bare connect that closes right away: no data, nothing to trust. Lantern only
/// looks for apps sooner, the way it would anyway. On a device the ring reaches nothing (the
/// phone can't open a connection to the Mac) and fails at once; there, Lantern's probing finds
/// the app.
public final class Doorbell: @unchecked Sendable {
    /// Just below the apps' ports.
    public static let port: UInt16 = 47_209

    private let listener: NWListener
    private let queue = DispatchQueue(label: "dev.lantern.doorbell")
    private let onRing: @Sendable () -> Void

    /// Lantern's side. Listens on 127.0.0.1 only. Throws if the port is taken (another Lantern
    /// on this Mac): that copy finds apps by probing alone.
    public init(port: UInt16 = Doorbell.port, onRing: @escaping @Sendable () -> Void) throws {
        let parameters = NWParameters.tcp
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { throw NWError.posix(.EINVAL) }
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: nwPort)
        parameters.allowLocalEndpointReuse = false
        listener = try NWListener(using: parameters)
        self.onRing = onRing
    }

    public func start() {
        listener.newConnectionHandler = { [onRing] connection in
            connection.cancel()
            onRing()
        }
        listener.start(queue: queue)
    }

    public func stop() {
        listener.cancel()
    }

    /// The app's side: one loopback connect, which succeeds or fails at once.
    public static func ring(port: UInt16 = Doorbell.port) {
        _ = LoopbackProbe.isListening(port: port)
    }
}
