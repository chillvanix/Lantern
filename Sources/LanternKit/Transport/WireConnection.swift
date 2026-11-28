//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Network

/// One framed, bidirectional connection between an app and a host.
///
/// The actor runs on the same serial queue that `NWConnection` delivers its callbacks on
/// (a custom executor), so every callback enters the actor with `assumeIsolated`
/// synchronously: no extra hop, no unordered `Task`s, and no locks.
public actor WireConnection {
    public enum Event: Sendable {
        case ready
        case message(Envelope)
        case closed(reason: String?)
    }

    /// Raw byte access for a handshake that runs before framing starts (the usbmuxd tunnel).
    public struct RawIO: Sendable {
        fileprivate let connection: WireConnection
        public func send(_ data: Data) async throws { try await connection.rawSend(data) }
        public func receive(exactly count: Int) async throws -> Data { try await connection.rawReceive(count) }
    }

    public typealias Prelude = @Sendable (RawIO) async throws -> Void

    public nonisolated let id = UUID()
    public nonisolated let endpoint: NWEndpoint
    /// Every state change and inbound message, in order. Finishes after `.closed`.
    public nonisolated let events: AsyncStream<Event>

    private let connection: NWConnection
    private let queue: DispatchSerialQueue
    private let continuation: AsyncStream<Event>.Continuation
    private let maximumInboundLength: Int
    private let prelude: Prelude?
    private var isClosed = false

    public nonisolated var unownedExecutor: UnownedSerialExecutor {
        queue.asUnownedSerialExecutor()
    }

    /// Outbound connection (host → app).
    public init(to endpoint: NWEndpoint, prelude: Prelude? = nil) {
        self.init(
            NWConnection(to: endpoint, using: .lantern()),
            maximumInboundLength: WireFrame.maximumLength,
            prelude: prelude
        )
    }

    /// Wraps a connection handed out by `NWListener` (app side).
    /// - Parameter maximumInboundLength: frames above this close the connection. Apps set
    ///   it low: hosts only ever send small commands.
    public init(_ connection: NWConnection, maximumInboundLength: Int = WireFrame.maximumLength, prelude: Prelude? = nil) {
        self.connection = connection
        self.endpoint = connection.endpoint
        self.maximumInboundLength = maximumInboundLength
        self.prelude = prelude
        self.queue = DispatchSerialQueue(label: "dev.lantern.connection")
        (events, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
    }

    public func start() {
        connection.stateUpdateHandler = { [weak self] state in
            self?.assumeIsolated { $0.handle(state) }
        }
        connection.start(queue: queue)
    }

    /// Sends one envelope and waits until the network stack has taken it.
    public func send(_ envelope: Envelope) async throws {
        guard !isClosed else { throw NWError.posix(.ENOTCONN) }
        let frame = try checkedFrame(envelope)
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: frame, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    /// Fire-and-forget send. Envelopes posted from one thread go out in the order posted:
    /// the work is queued on the connection's own serial queue, not in a new `Task`.
    public nonisolated func post(_ envelope: Envelope) {
        queue.async { [self] in
            assumeIsolated { connection in
                guard !connection.isClosed, let frame = try? connection.checkedFrame(envelope) else { return }
                connection.connection.send(content: frame, completion: .idempotent)
            }
        }
    }

    public func cancel() {
        close(reason: nil)
    }

    // MARK: - Lifecycle

    private func handle(_ state: NWConnection.State) {
        switch state {
        case .ready:
            guard let prelude else { return becomeReady() }
            Task {
                do {
                    try await prelude(RawIO(connection: self))
                    becomeReady()
                } catch {
                    close(reason: error.localizedDescription)
                }
            }
        case .failed(let error), .waiting(let error):
            // `.waiting` is typically "connection refused" while the app restarts; don't hang.
            close(reason: error.localizedDescription)
        case .cancelled:
            close(reason: nil)
        default:
            break
        }
    }

    private func becomeReady() {
        guard !isClosed else { return }
        continuation.yield(.ready)
        receiveHeader()
    }

    private func close(reason: String?) {
        guard !isClosed else { return }
        isClosed = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        continuation.yield(.closed(reason: reason))
        continuation.finish()
    }

    private func checkedFrame(_ envelope: Envelope) throws -> Data {
        let frame = WireFrame.encode(envelope)
        // Never send what the other side is guaranteed to reject; it would drop the link.
        let payload = frame.count - WireFrame.headerSize
        guard payload <= WireFrame.maximumLength else { throw WireFrame.Error.tooLarge(payload) }
        return frame
    }

    // MARK: - Framed receive

    private func receiveHeader() {
        let size = WireFrame.headerSize
        connection.receive(minimumIncompleteLength: size, maximumLength: size) { [weak self] data, _, isComplete, error in
            self?.assumeIsolated { connection in
                connection.didReceiveHeader(data, isComplete: isComplete, error: error)
            }
        }
    }

    private func didReceiveHeader(_ data: Data?, isComplete: Bool, error: NWError?) {
        if let error { return close(reason: error.localizedDescription) }
        guard let data, !data.isEmpty else {
            return isComplete ? close(reason: nil) : receiveHeader()
        }
        do {
            let length = try WireFrame.payloadLength(header: data, maximum: maximumInboundLength)
            receivePayload(length: length)
        } catch {
            close(reason: "Rejected frame: \(error)")
        }
    }

    private func receivePayload(length: Int) {
        connection.receive(minimumIncompleteLength: length, maximumLength: length) { [weak self] data, _, _, error in
            self?.assumeIsolated { connection in
                connection.didReceivePayload(data, error: error)
            }
        }
    }

    private func didReceivePayload(_ data: Data?, error: NWError?) {
        if let error { return close(reason: error.localizedDescription) }
        guard let data, let envelope = try? WireFrame.decode(payload: data) else {
            return close(reason: "Malformed frame")
        }
        continuation.yield(.message(envelope))
        receiveHeader()
    }

    // MARK: - Raw I/O (prelude only)

    fileprivate func rawSend(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error { continuation.resume(throwing: error) } else { continuation.resume() }
            })
        }
    }

    fileprivate func rawReceive(_ count: Int) async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, data.count == count {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: NWError.posix(.ECONNRESET))
                }
            }
        }
    }
}

/// Checks whether anything listens on a loopback port with a plain BSD socket.
/// Loopback connects succeed or fail instantly, and unlike Network.framework this logs
/// nothing — so the host can poll 20 ports every second without flooding the console.
public enum LoopbackProbe {
    public static func isListening(port: UInt16) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var noSigPipe: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }
}
