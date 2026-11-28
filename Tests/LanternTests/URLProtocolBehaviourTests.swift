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

/// HTTP/1.1 server on 127.0.0.1 with a routing closure; reads whole requests (headers + body).
private final class RoutingServer: @unchecked Sendable {
    struct Request: Sendable {
        let method: String
        let path: String
        let body: Data
    }

    typealias Route = @Sendable (Request) -> (status: String, headers: [String: String], body: Data)

    private let listener: NWListener
    private let queue = DispatchQueue(label: "routing-server")
    private let route: Route
    private let log = OSAllocatedUnfairLock(initialState: [Request]())
    var requests: [Request] { log.withLock { $0 } }

    init(route: @escaping Route) throws {
        listener = try NWListener(using: .tcp, on: .any)
        self.route = route
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: self.queue)
            self.read(connection, buffer: Data())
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

    private func read(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, _ in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }
            guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else {
                return isComplete ? connection.cancel() : self.read(connection, buffer: buffer)
            }
            let head = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self)
            let length = head.split(separator: "\r\n")
                .first { $0.lowercased().hasPrefix("content-length:") }
                .flatMap { Int($0.split(separator: ":")[1].trimmingCharacters(in: .whitespaces)) } ?? 0
            let body = buffer[headerEnd.upperBound...]
            guard body.count >= length else { return self.read(connection, buffer: buffer) }
            let line = head.split(separator: "\r\n").first?.split(separator: " ") ?? []
            let request = Request(method: String(line.first ?? ""), path: String(line.dropFirst().first ?? ""), body: Data(body.prefix(length)))
            self.log.withLock { $0.append(request) }
            let (status, headers, responseBody) = self.route(request)
            var response = "HTTP/1.1 \(status)\r\nContent-Length: \(responseBody.count)\r\nConnection: close\r\n"
            headers.forEach { response += "\($0.key): \($0.value)\r\n" }
            response += "\r\n"
            connection.send(content: Data(response.utf8) + responseBody, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}

/// A delegate that refuses to follow redirects, as an OAuth flow would.
private final class StopAtRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// A URL protocol the *app* registered (request stubs in tests, for example).
private final class AppStub: URLProtocol, @unchecked Sendable {
    override static func canInit(with request: URLRequest) -> Bool { request.url?.host == "stubbed.lantern.test" }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/plain"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("from the app's stub".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

extension SharedNetworkState {
@Suite("URLProtocol behaviour", .serialized, .timeLimit(.minutes(2)))
struct URLProtocolBehaviourTests {
    init() {
        NetworkInterceptor.install(allSessions: true, maximumBodySize: 1024, redactedHeaders: SharedNetworkState.redactedHeaders)
    }

    @Test func theAppsDelegateDecidesAboutRedirects() async throws {
        let server = try RoutingServer { request in
            request.path == "/start" ? ("302 Found", ["Location": "/final"], Data()) : ("200 OK", [:], Data("final".utf8))
        }
        let port = try await server.start()
        defer { server.stop() }

        let url = URL(string: "http://127.0.0.1:\(port)/start")!
        let (_, response) = try await URLSession.shared.data(for: URLRequest(url: url), delegate: StopAtRedirect())

        #expect((response as? HTTPURLResponse)?.statusCode == 302) // not silently followed
        #expect(server.requests.map(\.path) == ["/start"])
        #expect(NetworkRecorder.shared.transactions.history().last { $0.url == url.absoluteString }?.statusCode == 302)
    }

    @Test func followedRedirectsWorkAndEachHopIsRecorded() async throws {
        let server = try RoutingServer { request in
            request.path == "/a" ? ("301 Moved", ["Location": "/b"], Data()) : ("200 OK", [:], Data("b".utf8))
        }
        let port = try await server.start()
        defer { server.stop() }

        let (data, response) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/a")!)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: data, as: UTF8.self) == "b")
        let urls = NetworkRecorder.shared.transactions.history().map(\.url)
        #expect(urls.contains("http://127.0.0.1:\(port)/a") && urls.contains("http://127.0.0.1:\(port)/b"))
    }

    /// Bodies over 8 MB are spooled to disk; a 307 must still be able to send them again.
    @Test func aLargeUploadSurvivesA307() async throws {
        let payload = Data(repeating: 0x5A, count: 9 * 1024 * 1024)
        let server = try RoutingServer { request in
            request.path == "/upload" ? ("307 Temporary Redirect", ["Location": "/upload-here"], Data()) : ("201 Created", [:], Data("ok".utf8))
        }
        let port = try await server.start()
        defer { server.stop() }

        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/upload")!)
        request.httpMethod = "PUT"
        let (_, response) = try await URLSession.shared.upload(for: request, from: payload)

        #expect((response as? HTTPURLResponse)?.statusCode == 201)
        #expect(server.requests.map(\.body.count) == [payload.count, payload.count])
    }

    @Test func urlProtocolsTheAppRegisteredStillAnswer() async throws {
        URLProtocol.registerClass(AppStub.self)
        // Lantern registered last, so asked first.
        NetworkInterceptor.install(allSessions: true, maximumBodySize: 1024, redactedHeaders: SharedNetworkState.redactedHeaders)
        defer { URLProtocol.unregisterClass(AppStub.self) }

        let url = URL(string: "https://stubbed.lantern.test/profile")!
        let (data, _) = try await URLSession.shared.data(from: url)

        #expect(String(decoding: data, as: UTF8.self) == "from the app's stub")
        #expect(NetworkRecorder.shared.transactions.history().contains { $0.url == url.absoluteString && $0.state == .completed })
    }
}
}
