//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Network
import Testing
@testable import Lantern
@testable import LanternKit

extension SharedNetworkState {
/// How fast a host gets to the app: mock rules apply only once it has, so every millisecond
/// here is a request at launch that can or can't be mocked.
@Suite("Runtime connect", .serialized, .timeLimit(.minutes(1)))
struct RuntimeConnectTests {
    private let device = DeviceDescription(
        name: "Test", model: "Test", systemName: "iOS", systemVersion: "26.0", isSimulator: true, appIcon: nil
    )

    @Test func theAppListensRightAfterStart() async throws {
        let runtime = LanternRuntime()
        let started = ContinuousClock.now
        await runtime.start(.init(features: [.network]), device: device)
        _ = try await port(of: runtime)
        await runtime.stop()
        // Loose, for slow CI runners; before, the app listened only after the main thread was free.
        #expect(ContinuousClock.now - started < .seconds(2))
    }

    /// A long history mustn't hold the host's rules back: they're applied while it's still sent.
    @Test func aHostsRulesApplyWithoutWaitingForTheHistory() async throws {
        defer {
            ResponseMocks.shared.removeAll()
            NetworkRecorder.shared.transactions.removeAll()
        }
        for index in 0..<500 {
            _ = NetworkRecorder.shared.begin(
                URLRequest(url: URL(string: "https://history.lantern.test/\(index)")!), bodyPrefix: Data(count: 8_192), bodySize: 8_192
            )
        }
        let runtime = LanternRuntime()
        await runtime.start(.init(features: [.network]), device: device)
        let host = WireConnection(to: .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: try await port(of: runtime))!))
        await host.start()

        var events = host.events.makeAsyncIterator()
        while let event = await events.next() {
            if case .ready = event { break }
        }
        try await host.send(Envelope(AppChannel.self, host: .hello(hostName: "Test host", protocolVersion: LanternService.protocolVersion)))
        while let event = await events.next() {
            if case .message(let envelope) = event, envelope.plugin == .app { break }
        }
        let rule = MockRule(urlPattern: "https://mock.lantern.test/launch")
        try await host.send(Envelope(NetworkChannel.self, host: .setMocks([rule])))

        let deadline = ContinuousClock.now + .seconds(2)
        while ResponseMocks.shared.all.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(ResponseMocks.shared.all.map(\.id) == [rule.id])
        await host.cancel()
        await runtime.stop()
    }

    private func port(of runtime: LanternRuntime) async throws -> UInt16 {
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
            if let port = await runtime.port { return port }
            try await Task.sleep(for: .milliseconds(2))
        }
        throw CancellationError()
    }
}
}
