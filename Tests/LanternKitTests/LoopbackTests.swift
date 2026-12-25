//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Network
import Testing
@testable import LanternKit

/// Real sockets over 127.0.0.1: framing survives TCP segmentation and both directions work.
@Suite("Loopback transport", .timeLimit(.minutes(1)))
struct LoopbackTests {
    @Test func exchangesMessagesBothWays() async throws {
        let listener = try WireListener(port: .any)
        let port = try await listener.start()
        defer { Task { await listener.stop() } }

        // App side: answer every hello with a 2 MB snapshot (forces multi-segment reads).
        let server = Task {
            for await connection in listener.connections {
                await connection.start()
                for await event in connection.events {
                    guard case .message(let envelope) = event,
                          case .hello = try envelope.hostMessage(of: AppChannel.self) else { continue }
                    let entries = (0..<2_000).map { DefaultsEntry(key: "key\($0)", value: .string(String(repeating: "x", count: 1_000))) }
                    try await connection.send(Envelope(DefaultsChannel.self, device: .snapshot(
                        DefaultsSnapshot(suite: nil, entries: entries, availableSuites: [])
                    )))
                }
                return
            }
        }

        let client = WireConnection(to: .hostPort(host: "127.0.0.1", port: port))
        await client.start()

        var snapshot: DefaultsSnapshot?
        for await event in client.events {
            switch event {
            case .ready:
                try await client.send(Envelope(AppChannel.self, host: .hello(hostName: "Tests", protocolVersion: 1)))
            case .message(let envelope):
                if case .snapshot(let value) = try envelope.deviceMessage(of: DefaultsChannel.self) {
                    snapshot = value
                    await client.cancel()
                }
            case .closed:
                break
            }
        }

        #expect(snapshot?.entries.count == 2_000)
        #expect(snapshot?.entries.last?.key == "key1999")
        server.cancel()
    }

    @Test func reportsClosureWhenTheAppGoesAway() async throws {
        let listener = try WireListener(port: .any)
        let port = try await listener.start()
        Task {
            for await connection in listener.connections {
                await connection.start()
                try? await Task.sleep(for: .milliseconds(100))
                await connection.cancel()
            }
        }

        let events = await collectEvents(WireConnection(to: .hostPort(host: "127.0.0.1", port: port)))
        #expect(events.contains("ready") && events.last == "closed")
        await listener.stop()
    }

    @Test func postedEnvelopesArriveInOrder() async throws {
        let listener = try WireListener(port: .any)
        let port = try await listener.start()
        let received = Task { () -> [String] in
            var keys: [String] = []
            for await connection in listener.connections {
                await connection.start()
                for await event in connection.events {
                    guard case .message(let envelope) = event,
                          case .remove(let key, _) = try? envelope.hostMessage(of: DefaultsChannel.self) else { continue }
                    keys.append(key)
                    if keys.count == 300 { return keys }
                }
            }
            return keys
        }

        let client = WireConnection(to: .hostPort(host: "127.0.0.1", port: port))
        await client.start()
        for await event in client.events {
            guard case .ready = event else { continue }
            for index in 0..<300 {
                client.post(try Envelope(DefaultsChannel.self, host: .remove(key: "k\(index)", suite: nil)))
            }
            break
        }
        #expect(await received.value == (0..<300).map { "k\($0)" })
        await client.cancel()
        await listener.stop()
    }

    @Test func appRejectsOversizedHostMessages() async throws {
        let listener = try WireListener(port: .any)
        let port = try await listener.start()
        let serverEvents = Task { () -> [String] in
            for await connection in listener.connections {
                await connection.start()
                return await collectEvents(connection, alreadyStarted: true)
            }
            return []
        }

        let client = WireConnection(to: .hostPort(host: "127.0.0.1", port: port))
        await client.start()
        for await event in client.events {
            guard case .ready = event else { continue }
            let big = PlistValue.data(Data(count: 2 * 1024 * 1024))
            // The app may reset the connection mid-send; that is the expected outcome.
            try? await client.send(Envelope(DefaultsChannel.self, host: .set(key: "big", value: big, suite: nil)))
            break
        }
        let events = await serverEvents.value
        #expect(!events.contains("message"))
        #expect(events.last == "closed")
        await client.cancel()
        await listener.stop()
    }
}

@Suite("Loopback isolation", .timeLimit(.minutes(1)))
struct LoopbackIsolationTests {
    /// The whole point of the default transport: nothing on the network can connect.
    @Test func loopbackListenerIsUnreachableFromTheNetwork() async throws {
        guard let address = Self.externalIPv4Address() else { return } // No network interface (sandboxed CI).
        let listener = try WireListener(port: .any)
        let port = try await listener.start()
        defer { Task { await listener.stop() } }

        let events = await collectEvents(WireConnection(to: .hostPort(host: .ipv4(address), port: port)))
        #expect(!events.contains("ready"), "Connected to the loopback listener via \(address)")
    }

    static func externalIPv4Address() -> IPv4Address? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let interface = pointer.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  interface.ifa_flags & UInt32(IFF_LOOPBACK) == 0, interface.ifa_flags & UInt32(IFF_UP) != 0 else { continue }
            let ipv4 = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            return withUnsafeBytes(of: ipv4) { IPv4Address(Data($0)) }
        }
        return nil
    }
}

/// Starts (unless told otherwise) and drains a connection, returning event names.
func collectEvents(_ connection: WireConnection, alreadyStarted: Bool = false) async -> [String] {
    if !alreadyStarted { await connection.start() }
    var names: [String] = []
    for await event in connection.events {
        switch event {
        case .ready: names.append("ready")
        case .message: names.append("message")
        case .closed: names.append("closed")
        }
    }
    return names
}

@Suite("Loopback probe")
struct LoopbackProbeTests {
    @Test func detectsListenersAndClosedPorts() async throws {
        let listener = try WireListener(port: .any)
        let port = try await listener.start()
        #expect(LoopbackProbe.isListening(port: port.rawValue))
        await listener.stop()
        try await Task.sleep(for: .milliseconds(100))
        #expect(!LoopbackProbe.isListening(port: port.rawValue))
    }

    /// Used to wait forever.
    @Test func aStoppedListenerRefusesToStart() async throws {
        let listener = try WireListener(port: .any)
        await listener.stop()
        await #expect(throws: CancellationError.self) { try await listener.start() }
    }
}
