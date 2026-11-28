//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Alamofire
import Foundation
import Network
import Testing
@testable import Lantern
@testable import LanternAlamofire

/// Minimal HTTP server on 127.0.0.1 answering every request with a fixed JSON body.
private final class JSONServer: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "json-server")

    init() throws { listener = try NWListener(using: .tcp, on: .any) }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [queue] connection in
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { _, _, _, _ in
                let body = #"{"order":"ord_51k2m","status":"accepted"}"#
                let response = "HTTP/1.1 201 Created\r\nContent-Type: application/json\r\nContent-Length: \(body.utf8.count)\r\n"
                    + "Connection: close\r\n\r\n\(body)"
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

@Suite("Alamofire monitor", .serialized)
struct LanternMonitorTests {
    @Test func recordsAlamofireRequestsWithoutReroutingThem() async throws {
        let server = try JSONServer()
        let port = try await server.start()
        defer { server.stop() }
        NetworkRecorder.shared.configure(isEnabled: true, maximumBodySize: 1024, redactedHeaders: ["Authorization"])

        let session = Session(configuration: .ephemeral, eventMonitors: [LanternMonitor()])
        let url = "http://127.0.0.1:\(port)/v2/orders"
        let response = await session.request(
            url, method: .post, parameters: ["drink": "Flat White"], encoder: JSONParameterEncoder.default,
            headers: ["Authorization": "Bearer secret"]
        ).serializingData().response

        #expect(response.response?.statusCode == 201)

        // The monitor reports on its own queue; give it a moment.
        try await Task.sleep(for: .milliseconds(200))
        let recorded = try #require(NetworkRecorder.shared.transactions.history().last { $0.url == url })
        #expect(recorded.method == "POST")
        #expect(recorded.state == .completed)
        #expect(recorded.statusCode == 201)
        #expect(recorded.requestBody.map { String(decoding: $0.data, as: UTF8.self) } == #"{"drink":"Flat White"}"#)
        #expect(recorded.responseBody.map { String(decoding: $0.data, as: UTF8.self) }?.contains("ord_51k2m") == true)
        #expect(recorded.requestHeaders[name: "Authorization"] == NetworkRecorder.redactedPlaceholder)
    }

    @Test func recordsNothingWhenLanternIsOff() async throws {
        NetworkRecorder.shared.configure(isEnabled: false)
        defer { NetworkRecorder.shared.configure(isEnabled: true) }
        #expect(Lantern.recordRequest(URLRequest(url: URL(string: "https://example.com")!)) == nil)
    }
}
