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
/// For paths in `slowBodies`, the headers go out at once and the body `bodyDelay` later — as
/// a far-away server's 3xx with a "Redirecting to …" body arrives.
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
    private let slowBodies: Set<String>
    private let bodyDelay: TimeInterval
    private let log = OSAllocatedUnfairLock(initialState: [Request]())
    var requests: [Request] { log.withLock { $0 } }

    init(slowBodies: Set<String> = [], bodyDelay: TimeInterval = 0.5, route: @escaping Route) throws {
        listener = try NWListener(using: .tcp, on: .any)
        self.route = route
        self.slowBodies = slowBodies
        self.bodyDelay = bodyDelay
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
            guard self.slowBodies.contains(request.path) else {
                return connection.send(content: Data(response.utf8) + responseBody, completion: .contentProcessed { _ in connection.cancel() })
            }
            connection.send(content: Data(response.utf8), completion: .idempotent)
            self.queue.asyncAfter(deadline: .now() + self.bodyDelay) {
                connection.send(content: responseBody, completion: .contentProcessed { _ in connection.cancel() })
            }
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
        let row = NetworkRecorder.shared.transactions.history().last { $0.url == url.absoluteString }
        #expect(row?.statusCode == 302)
        #expect(row?.state == .completed)
        #expect(row?.redirectedTo == nil) // the app stopped here; there is no next hop
    }

    /// The same refusal when the 3xx body takes longer than the grace period to arrive.
    @Test func aRefusedRedirectWithASlowBodyEndsAsTheBare3xx() async throws {
        let server = try RoutingServer(slowBodies: ["/start"]) { request in
            request.path == "/start" ? ("302 Found", ["Location": "/final"], Data("Found. Redirecting to /final".utf8)) : ("200 OK", [:], Data())
        }
        let port = try await server.start()
        defer { server.stop() }

        let url = URL(string: "http://127.0.0.1:\(port)/start")!
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url), delegate: StopAtRedirect())

        #expect((response as? HTTPURLResponse)?.statusCode == 302)
        #expect(String(decoding: data, as: UTF8.self) == "Found. Redirecting to /final")
        let row = NetworkRecorder.shared.transactions.history().last { $0.url == url.absoluteString }
        #expect(row?.state == .completed && row?.errorDescription == nil && row?.redirectedTo == nil)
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

    /// A followed redirect is a successful hop, not an error — even when the system stops
    /// it before the 3xx body has arrived (Hugging Face: 302 + "Found. Redirecting to …").
    @Test func aFollowedRedirectWithASlowBodyIsRecordedAsARedirect() async throws {
        try await expectRedirectHop(status: "302 Found", location: { "http://127.0.0.1:\($0)/b" }, download: false)
    }

    /// Hugging Face's `.json` files: 307, relative `Location`, a text body, fetched with `download`.
    @Test func aFollowed307WithARelativeLocationIsRecordedAsARedirect() async throws {
        try await expectRedirectHop(status: "307 Temporary Redirect", location: { _ in "/b" }, download: true)
    }

    private func expectRedirectHop(status: String, location: @escaping @Sendable (UInt16) -> String, download: Bool) async throws {
        let port = OSAllocatedUnfairLock<UInt16>(initialState: 0)
        let server = try RoutingServer(slowBodies: ["/a"]) { request in
            request.path == "/a"
                ? (status, ["Location": location(port.withLock { $0 }), "Content-Type": "text/plain"], Data("Redirecting to /b".utf8))
                : ("200 OK", ["Content-Type": "text/plain"], Data("b".utf8))
        }
        let listening = try await server.start()
        port.withLock { $0 = listening }
        defer { server.stop() }

        let url = URL(string: "http://127.0.0.1:\(listening)/a")!
        let body: Data
        let response: URLResponse
        if download {
            let (file, fileResponse) = try await URLSession.shared.download(from: url)
            body = try Data(contentsOf: file)
            response = fileResponse
        } else {
            (body, response) = try await URLSession.shared.data(from: url)
        }

        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        #expect(String(decoding: body, as: UTF8.self) == "b")
        let history = NetworkRecorder.shared.transactions.history()
        let hop = history.last { $0.url == url.absoluteString }
        #expect(hop?.statusCode == Int(status.prefix(3)))
        #expect(hop?.state == .completed)
        #expect(hop?.errorDescription == nil)
        #expect(hop?.redirectedTo == "http://127.0.0.1:\(listening)/b")
        let next = history.last { $0.url == "http://127.0.0.1:\(listening)/b" }
        #expect(next?.statusCode == 200 && next?.redirectedTo == nil)
    }

    /// Cancelling a request is still a failure when no redirect is involved.
    @Test func aRequestTheAppCancelsIsRecordedAsCancelled() async throws {
        let server = try RoutingServer(slowBodies: ["/slow"], bodyDelay: 2) { _ in ("200 OK", [:], Data("late".utf8)) }
        let port = try await server.start()
        defer { server.stop() }

        let url = URL(string: "http://127.0.0.1:\(port)/slow")!
        let task = Task { try await URLSession.shared.data(from: url) }
        try await Task.sleep(for: .milliseconds(300))
        task.cancel()
        _ = await task.result

        try await Task.sleep(for: .milliseconds(100)) // the inner task's completion hops threads
        let row = NetworkRecorder.shared.transactions.history().last { $0.url == url.absoluteString }
        #expect(row?.state == .failed)
        #expect(row?.redirectedTo == nil)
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

    /// The system asks about `ws://` as `http://`; intercepted, the socket never opened (-1005).
    @Test(arguments: [true, false])
    func webSocketsConnect(shared: Bool) async throws {
        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
        let listener = try NWListener(using: parameters, on: .any)
        defer { listener.cancel() }
        listener.newConnectionHandler = { connection in
            connection.start(queue: .global())
            let text = NWConnection.ContentContext(identifier: "text", metadata: [NWProtocolWebSocket.Metadata(opcode: .text)])
            connection.send(content: Data("hello".utf8), contentContext: text, isComplete: true, completion: .idempotent)
        }
        let port: UInt16 = await withCheckedContinuation { continuation in
            listener.stateUpdateHandler = { state in
                guard case .ready = state else { return }
                listener.stateUpdateHandler = nil
                continuation.resume(returning: listener.port!.rawValue)
            }
            listener.start(queue: .global())
        }

        let session = shared ? URLSession.shared : URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)/")!)
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }
        guard case .string("hello") = try await task.receive() else {
            Issue.record("Expected the server's greeting")
            return
        }
    }

    /// A body that can't be read to its end isn't sent as if it were whole.
    @Test func aBodyStreamThatFailsIsAnError() throws {
        let folder = FileManager.default.temporaryDirectory // opens, but reading a folder fails
        let stream = try #require(InputStream(url: folder))
        #expect(StreamDrain(stream, prefixLimit: 10, inMemoryLimit: 10).error != nil)
        #expect(StreamDrain(InputStream(data: Data("ok".utf8)), prefixLimit: 10, inMemoryLimit: 10).error == nil)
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
