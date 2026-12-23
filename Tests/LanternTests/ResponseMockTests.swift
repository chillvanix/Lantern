//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Network
import os
import Testing
@testable import Lantern
@testable import LanternKit

/// Answers every request with `200 real` and counts them, so a test can tell whether a
/// request reached the network.
private final class CountingServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "counting-server")
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var hits: Int { count.withLock { $0 } }

    init() throws {
        listener = try NWListener(using: .tcp, on: .any)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [queue, count] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { _, _, _, _ in
                count.withLock { $0 += 1 }
                let response = "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 4\r\nConnection: close\r\n\r\nreal"
                connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state {
                    listener.stateUpdateHandler = nil
                    continuation.resume(returning: listener.port!.rawValue)
                }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }
}

extension SharedNetworkState {
@Suite("Response mocks", .serialized, .timeLimit(.minutes(1)))
struct ResponseMockTests {
    init() {
        NetworkInterceptor.install(allSessions: true, maximumBodySize: 1024, redactedHeaders: SharedNetworkState.redactedHeaders)
    }

    private func row(_ url: URL) -> HTTPTransaction? {
        NetworkRecorder.shared.transactions.history().last { $0.url == url.absoluteString }
    }

    @Test func aMatchingRuleAnswersInsteadOfTheNetwork() async throws {
        let server = try CountingServer()
        let port = try await server.start()
        defer { server.stop(); ResponseMocks.shared.removeAll() }

        let rule = MockRule(
            method: "GET", urlPattern: "http://127.0.0.1:\(port)/todos/*", statusCode: 418,
            headers: [HTTPHeader(name: "Content-Type", value: "application/json"), HTTPHeader(name: "X-Mocked", value: "yes")],
            body: Data(#"{"title":"mocked"}"#.utf8)
        )
        ResponseMocks.shared.replace(with: [rule])

        let url = URL(string: "http://127.0.0.1:\(port)/todos/1")!
        let (data, response) = try await URLSession.shared.data(from: url)
        let http = try #require(response as? HTTPURLResponse)

        #expect(http.statusCode == 418)
        #expect(http.value(forHTTPHeaderField: "X-Mocked") == "yes")
        #expect(String(decoding: data, as: UTF8.self) == #"{"title":"mocked"}"#)
        #expect(server.hits == 0)
        let recorded = try #require(row(url))
        #expect(recorded.mockRuleID == rule.id)
        #expect(recorded.statusCode == 418 && recorded.state == .completed)
        #expect(recorded.responseBody?.contentType == "application/json")
        #expect(recorded.responseHeaders[name: "Content-Length"] == "18")
    }

    @Test func sessionsTheAppBuildsAreMockedToo() async throws {
        let server = try CountingServer()
        let port = try await server.start()
        defer { server.stop(); ResponseMocks.shared.removeAll() }
        ResponseMocks.shared.replace(with: [MockRule(urlPattern: "http://127.0.0.1:\(port)/*", body: Data("mock".utf8))])

        // The way Alamofire builds its session.
        let session = URLSession(configuration: .default, delegate: nil, delegateQueue: OperationQueue())
        let (data, _) = try await session.data(from: URL(string: "http://127.0.0.1:\(port)/custom")!)

        #expect(String(decoding: data, as: UTF8.self) == "mock")
        #expect(server.hits == 0)
    }

    @Test func requestsNoRuleMatchesGoToTheNetwork() async throws {
        let server = try CountingServer()
        let port = try await server.start()
        defer { server.stop(); ResponseMocks.shared.removeAll() }
        ResponseMocks.shared.replace(with: [
            MockRule(method: "POST", urlPattern: "http://127.0.0.1:\(port)/a", body: Data("wrong method".utf8)),
            MockRule(isEnabled: false, urlPattern: "http://127.0.0.1:\(port)/a", body: Data("disabled".utf8)),
            MockRule(urlPattern: "http://127.0.0.1:\(port)/other", body: Data("other path".utf8)),
        ])

        let url = URL(string: "http://127.0.0.1:\(port)/a")!
        let (data, _) = try await URLSession.shared.data(from: url)

        #expect(String(decoding: data, as: UTF8.self) == "real")
        #expect(server.hits == 1)
        #expect(row(url)?.mockRuleID == nil)
    }

    @Test func theFirstMatchingRuleWins() async throws {
        defer { ResponseMocks.shared.removeAll() }
        ResponseMocks.shared.replace(with: [
            MockRule(urlPattern: "https://mock.lantern.test/users/42", body: Data("specific".utf8)),
            MockRule(urlPattern: "https://mock.lantern.test/*", body: Data("catch-all".utf8)),
        ])
        let (specific, _) = try await URLSession.shared.data(from: URL(string: "https://mock.lantern.test/users/42?expand=1")!)
        let (general, _) = try await URLSession.shared.data(from: URL(string: "https://mock.lantern.test/users/7")!)
        #expect(String(decoding: specific, as: UTF8.self) == "specific")
        #expect(String(decoding: general, as: UTF8.self) == "catch-all")
    }

    @Test func aDelayedMockArrivesLate() async throws {
        defer { ResponseMocks.shared.removeAll() }
        ResponseMocks.shared.replace(with: [MockRule(urlPattern: "https://mock.lantern.test/slow", body: Data("ok".utf8), delay: 0.4)])

        let url = URL(string: "https://mock.lantern.test/slow")!
        let clock = ContinuousClock()
        let started = clock.now
        let (data, _) = try await URLSession.shared.data(from: url)

        #expect(clock.now - started >= .milliseconds(380))
        #expect(String(decoding: data, as: UTF8.self) == "ok")
        #expect((row(url)?.duration ?? 0) >= 0.38)
    }

    @Test func cancellingDuringTheDelayEndsTheRowAsCancelled() async throws {
        defer { ResponseMocks.shared.removeAll() }
        ResponseMocks.shared.replace(with: [MockRule(urlPattern: "https://mock.lantern.test/never", body: Data("late".utf8), delay: 5)])

        let url = URL(string: "https://mock.lantern.test/never")!
        let task = Task { try await URLSession.shared.data(from: url) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        let result = await task.result

        #expect((try? result.get()) == nil)
        try await Task.sleep(for: .milliseconds(100))
        #expect(row(url)?.state == .failed)
    }

    @Test func aMocksCookiesAreStored() async throws {
        defer { ResponseMocks.shared.removeAll() }
        let url = URL(string: "https://cookies.lantern.test/login")!
        ResponseMocks.shared.replace(with: [MockRule(urlPattern: url.absoluteString, headers: [
            HTTPHeader(name: "Set-Cookie", value: "session=abc; Path=/"), HTTPHeader(name: "set-cookie", value: "theme=dark; Path=/"),
        ])])
        _ = try await URLSession.shared.data(from: url)

        let cookies = HTTPCookieStorage.shared.cookies(for: url) ?? []
        defer { cookies.forEach(HTTPCookieStorage.shared.deleteCookie) }
        #expect(Set(cookies.map { "\($0.name)=\($0.value)" }) == ["session=abc", "theme=dark"])
    }

    /// A second Mac connecting with no rules mustn't wipe the first one's; each host's rules
    /// leave with it.
    @Test func rulesBelongToTheHostThatSentThem() async throws {
        defer { ResponseMocks.shared.removeAll() }
        let plugin = NetworkPlugin()
        let (first, second) = (UUID(), UUID())
        let rule = MockRule(urlPattern: "https://mock.lantern.test/a")

        await plugin.receive(try Envelope(NetworkChannel.self, host: .setMocks([rule])), from: first)
        await plugin.receive(try Envelope(NetworkChannel.self, host: .setMocks([])), from: second)
        #expect(ResponseMocks.shared.all.map(\.id) == [rule.id])

        await plugin.peerDidDisconnect(second, isLast: false)
        #expect(ResponseMocks.shared.all.map(\.id) == [rule.id])
        await plugin.peerDidDisconnect(first, isLast: true)
        #expect(ResponseMocks.shared.all.isEmpty)
    }

    @Test func hostDataIsClamped() {
        ResponseMocks.shared.replace(with: [MockRule(urlPattern: "x", statusCode: 9_999, delay: .infinity)])
        defer { ResponseMocks.shared.removeAll() }
        let rule = ResponseMocks.shared.all[0]
        #expect(rule.statusCode == 599 && rule.delay == 0)
    }
}
}
