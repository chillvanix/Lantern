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

/// A one-route HTTP/1.1 server on 127.0.0.1, enough to exercise the interceptor for real.
private final class TinyHTTPServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "tiny-http")

    private let body: Data

    init(body: Data = Data(#"{"greeting":"hello","items":[1,2,3]}"#.utf8)) throws {
        listener = try NWListener(using: .tcp, on: .any)
        self.body = body
    }

    func start() async throws -> NWEndpoint.Port {
        listener.newConnectionHandler = { [queue, body] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { _, _, _, _ in
                let head = "HTTP/1.1 201 Created\r\nContent-Type: application/json\r\nX-Test: yes\r\nSet-Cookie: session=secret\r\n"
                    + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            listener.stateUpdateHandler = { [listener] state in
                switch state {
                case .ready: continuation.resume(returning: listener.port!)
                case .failed(let error): continuation.resume(throwing: error)
                default: break
                }
                if case .ready = state { listener.stateUpdateHandler = nil }
            }
            listener.start(queue: queue)
        }
    }

    func stop() { listener.cancel() }
}

extension SharedNetworkState {
@Suite("Network interception", .serialized)
struct NetworkInterceptorTests {
    @Test func recordsRequestsFromCustomSessions() async throws {
        let server = try TinyHTTPServer()
        let port = try await server.start()
        defer { server.stop() }
        NetworkInterceptor.install(allSessions: true, maximumBodySize: 1024, redactedHeaders: SharedNetworkState.redactedHeaders)

        // A session the app builds itself — only reachable through the swizzled getter.
        let session = URLSession(configuration: .ephemeral)
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port.rawValue)/orders?id=7")!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer super-secret", forHTTPHeaderField: "Authorization")
        request.httpBody = Data(#"{"coffee":"flat white"}"#.utf8)

        let (data, response) = try await session.data(for: request)

        #expect((response as? HTTPURLResponse)?.statusCode == 201)
        #expect(String(decoding: data, as: UTF8.self).contains("hello"))

        let recorded = try #require(NetworkRecorder.shared.transactions.history().last { $0.url.contains("/orders?id=7") })
        #expect(recorded.method == "POST")
        #expect(recorded.state == .completed)
        #expect(recorded.statusCode == 201)
        #expect(recorded.responseHeaders[name: "x-test"] == "yes")
        #expect(recorded.requestBody.map { String(decoding: $0.data, as: UTF8.self) } == #"{"coffee":"flat white"}"#)
        #expect(recorded.responseBody?.contentType == "application/json")
        #expect(recorded.duration != nil)
        #expect(recorded.requestHeaders[name: "Authorization"] == NetworkRecorder.redactedPlaceholder)
        #expect(recorded.responseHeaders[name: "Set-Cookie"] == NetworkRecorder.redactedPlaceholder)
    }

    @Test func capturesOnlyAPrefixOfLargeResponses() async throws {
        let payload = Data(repeating: 0x41, count: 3 * 1024 * 1024)
        let server = try TinyHTTPServer(body: payload)
        let port = try await server.start()
        defer { server.stop() }
        NetworkInterceptor.install(allSessions: true, maximumBodySize: 1024, redactedHeaders: SharedNetworkState.redactedHeaders)

        let url = URL(string: "http://127.0.0.1:\(port.rawValue)/big")!
        let (data, _) = try await URLSession(configuration: .default).data(from: url)

        #expect(data.count == payload.count) // the app still gets everything
        let recorded = try #require(NetworkRecorder.shared.transactions.history().last { $0.url == url.absoluteString })
        #expect(recorded.responseBody?.data.count == 1024)
        #expect(recorded.responseBody?.totalSize == payload.count)
        #expect(recorded.responseBody?.isTruncated == true)
    }

    /// The path a library like Alamofire takes: its own session, reported task by task.
    @Test func tracksTasksOfASessionLanternDoesNotIntercept() async throws {
        let server = try TinyHTTPServer()
        let port = try await server.start()
        defer { server.stop() }
        NetworkRecorder.shared.configure(isEnabled: true, maximumBodySize: 1024, redactedHeaders: SharedNetworkState.redactedHeaders)

        // Earlier tests may have instrumented every configuration; this one must stay plain.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = configuration.protocolClasses?.filter { $0 != LanternURLProtocol.self }
        let session = URLSession(configuration: configuration)

        let url = URL(string: "http://127.0.0.1:\(port.rawValue)/tracked?id=\(UUID().uuidString)")!
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("Bearer secret", forHTTPHeaderField: "Authorization")
        let upload = Data(#"{"size":"large"}"#.utf8)

        let data: Data = try await withCheckedThrowingContinuation { continuation in
            let box = OSAllocatedUnfairLock<URLSessionTask?>(initialState: nil)
            let task = session.uploadTask(with: request, from: upload) { data, _, error in
                if let task = box.withLock({ $0 }) { Lantern.track(task, finishedWith: data, error: error) }
                if let error { continuation.resume(throwing: error) } else { continuation.resume(returning: data ?? Data()) }
            }
            box.withLock { $0 = task }
            Lantern.track(task, body: upload)
            task.resume()
        }
        #expect(String(decoding: data, as: UTF8.self).contains("hello"))

        let rows = NetworkRecorder.shared.transactions.history().filter { $0.url == url.absoluteString }
        #expect(rows.count == 1) // observed, not intercepted as well
        let recorded = try #require(rows.first)
        #expect(recorded.method == "PUT")
        #expect(recorded.state == .completed)
        #expect(recorded.statusCode == 201)
        #expect(recorded.requestBody.map { String(decoding: $0.data, as: UTF8.self) } == #"{"size":"large"}"#)
        #expect(recorded.responseBody.map { String(decoding: $0.data, as: UTF8.self) }?.contains("hello") == true)
        #expect(recorded.requestHeaders[name: "Authorization"] == NetworkRecorder.redactedPlaceholder)
        #expect(recorded.responseHeaders[name: "Set-Cookie"] == NetworkRecorder.redactedPlaceholder)
    }

    @Test func recordsNothingWhenLanternIsOff() {
        NetworkRecorder.shared.configure(isEnabled: false)
        defer { NetworkRecorder.shared.configure(isEnabled: true) }
        #expect(Lantern.recordRequest(URLRequest(url: URL(string: "https://example.com")!)) == nil)
    }
}
}

@Suite("Upload bodies")
struct StreamDrainTests {
    @Test func smallBodiesStayInMemory() {
        let drain = StreamDrain(InputStream(data: Data(repeating: 1, count: 100)), prefixLimit: 10, inMemoryLimit: 1_000)
        #expect(drain.size == 100 && drain.data.count == 100 && drain.prefix.count == 10 && drain.file == nil)
    }

    @Test func largeBodiesSpoolToDisk() throws {
        let body = Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0) })
        let drain = StreamDrain(InputStream(data: body), prefixLimit: 16, inMemoryLimit: 100_000)
        let file = try #require(drain.file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(drain.data.isEmpty)
        #expect(try Data(contentsOf: file) == body)
        #expect(drain.prefix == body.prefix(16))
        #expect(drain.size == body.count)
    }
}
