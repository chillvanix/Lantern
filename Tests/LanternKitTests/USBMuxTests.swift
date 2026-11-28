//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Network
import Testing
@testable import LanternKit

@Suite("usbmuxd", .timeLimit(.minutes(1)))
struct USBMuxTests {
    @Test func encodesHeaderAndPlist() throws {
        let data = try USBMux.encode(["MessageType": "ListDevices"], tag: 7)
        let header = data.prefix(16)
        let length = UInt32(data.count)
        let expected = withUnsafeBytes(of: length.littleEndian, Array.init) + [1, 0, 0, 0, 8, 0, 0, 0, 7, 0, 0, 0]
        #expect(Array(header) == expected)
        #expect(try USBMux.payloadLength(header: Data(header)) == data.count - 16)
        #expect(try USBMux.decode(payload: data.dropFirst(16))["MessageType"] as? String == "ListDevices")
    }

    @Test func parsesTheDeviceList() {
        let devices = USBMux.parseDeviceList(["DeviceList": [
            ["DeviceID": 3, "Properties": ["SerialNumber": "00008110-ABC", "ConnectionType": "USB"]],
            ["DeviceID": 4, "Properties": ["SerialNumber": "00008110-DEF", "ConnectionType": "Network"]],
            ["Garbage": true],
        ]])
        #expect(devices.map(\.id) == [3, 4])
        #expect(devices.map(\.isUSB) == [true, false])
    }

    /// A fake usbmuxd over TCP: checks the Connect request, accepts it, then behaves like
    /// a Lantern app on the far side of the tunnel.
    @Test func tunnelsAfterASuccessfulConnect() async throws {
        let (port, requests) = try await FakeMux.start(replyCode: 0, thenSend: try Envelope(LogsChannel.self, device: .cleared))
        let connection = USBMux.connection(toDevice: 42, port: 47_210, via: .hostPort(host: "127.0.0.1", port: port))
        await connection.start()
        var gotEnvelope = false
        for await event in connection.events {
            if case .message(let envelope) = event, envelope.plugin == .logs {
                gotEnvelope = true
                await connection.cancel()
            }
        }
        #expect(gotEnvelope)
        let request = try #require(await requests.value)
        #expect(request.type == "Connect")
        #expect(request.deviceID == 42)
        #expect(request.port == Int(UInt16(47_210).bigEndian))
    }

    @Test func refusedConnectClosesWithoutBecomingReady() async throws {
        let (port, _) = try await FakeMux.start(replyCode: 3, thenSend: nil)
        let events = await collectEvents(USBMux.connection(toDevice: 1, port: 47_210, via: .hostPort(host: "127.0.0.1", port: port)))
        #expect(events == ["closed"])
    }

    /// Talks to the real daemon on this Mac; skipped where it isn't reachable.
    @Test func listsDevicesFromTheRealDaemon() async throws {
        guard FileManager.default.fileExists(atPath: USBMux.socketPath) else { return }
        let devices = try USBMux.listDevices()
        #expect(devices.allSatisfy { $0.id > 0 })
    }
}

private enum FakeMux {
    struct Request: Sendable {
        var type: String?
        var deviceID: Int?
        var port: Int?
    }

    static func start(replyCode: Int, thenSend envelope: Envelope?) async throws -> (NWEndpoint.Port, Task<Request?, Never>) {
        let listener = try NWListener(using: .tcp, on: .any)
        let queue = DispatchQueue(label: "fake-mux")
        let (connections, continuation) = AsyncStream.makeStream(of: NWConnection.self)
        listener.newConnectionHandler = { continuation.yield($0) }
        let port = try await withCheckedThrowingContinuation { (ready: CheckedContinuation<NWEndpoint.Port, Error>) in
            listener.stateUpdateHandler = { state in
                if case .ready = state { ready.resume(returning: listener.port!); listener.stateUpdateHandler = nil }
                if case .failed(let error) = state { ready.resume(throwing: error) }
            }
            listener.start(queue: queue)
        }
        let task = Task { () -> Request? in
            defer { listener.cancel() }
            for await connection in connections {
                connection.start(queue: queue)
                guard let header = await receive(connection, 16),
                      let length = try? USBMux.payloadLength(header: header),
                      let payload = await receive(connection, length),
                      let request = try? USBMux.decode(payload: payload) else { return nil }
                var reply = try? USBMux.encode(["MessageType": "Result", "Number": replyCode], tag: 2)
                if let envelope { reply?.append(WireFrame.encode(envelope)) }
                connection.send(content: reply, completion: .idempotent)
                if replyCode != 0 { connection.cancel() }
                return Request(type: request["MessageType"] as? String, deviceID: request["DeviceID"] as? Int, port: request["PortNumber"] as? Int)
            }
            return nil
        }
        return (port, task)
    }

    private static func receive(_ connection: NWConnection, _ count: Int) async -> Data? {
        await withCheckedContinuation { continuation in
            connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
                continuation.resume(returning: data)
            }
        }
    }
}
