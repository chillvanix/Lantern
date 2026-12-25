//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Network

/// App side: accepts host connections on loopback.
public actor WireListener {
    /// Every accepted connection, not yet started.
    public nonisolated let connections: AsyncStream<WireConnection>

    private let listener: NWListener
    private let maximumInboundLength: Int
    private let queue = DispatchSerialQueue(label: "dev.lantern.listener")
    private let continuation: AsyncStream<WireConnection>.Continuation
    private var readyWaiters: [CheckedContinuation<NWEndpoint.Port, Error>] = []
    private var isStopped = false

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    /// Listens on 127.0.0.1 only: reachable from this machine, a Simulator's host Mac, or a
    /// usbmuxd tunnel — never from the network. Needs no local-network permission.
    /// - Parameter maximumInboundLength: cap for frames *from hosts* on accepted connections.
    public init(port: NWEndpoint.Port, maximumInboundLength: Int = WireFrame.maximumHostMessageLength) throws {
        let parameters = NWParameters.lantern()
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: port)
        parameters.allowLocalEndpointReuse = false
        listener = try NWListener(using: parameters)
        self.maximumInboundLength = maximumInboundLength
        (connections, continuation) = AsyncStream.makeStream()
    }

    /// Starts listening and returns the bound port once the listener is ready.
    /// Throws if the port is taken, or if the listener was stopped: a stopped one can't start again.
    @discardableResult
    public func start() async throws -> NWEndpoint.Port {
        guard !isStopped else { throw CancellationError() }
        listener.newConnectionHandler = { [weak self] connection in
            self?.assumeIsolated { listener in
                _ = listener.continuation.yield(WireConnection(connection, maximumInboundLength: listener.maximumInboundLength))
            }
        }
        listener.stateUpdateHandler = { [weak self] state in
            self?.assumeIsolated { $0.handle(state) }
        }
        return try await withCheckedThrowingContinuation { continuation in
            readyWaiters.append(continuation)
            listener.start(queue: queue)
        }
    }

    public func stop() {
        isStopped = true
        listener.cancel()
        continuation.finish()
    }

    private func handle(_ state: NWListener.State) {
        switch state {
        case .ready:
            let port = listener.port ?? .any
            readyWaiters.forEach { $0.resume(returning: port) }
            readyWaiters.removeAll()
        case .failed(let error), .waiting(let error):
            readyWaiters.forEach { $0.resume(throwing: error) }
            readyWaiters.removeAll()
            listener.cancel()
            continuation.finish()
        case .cancelled:
            readyWaiters.forEach { $0.resume(throwing: CancellationError()) }
            readyWaiters.removeAll()
            continuation.finish()
        default:
            break
        }
    }
}
