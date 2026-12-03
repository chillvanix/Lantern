//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import os

/// Turns `URLRequest`/`URLResponse` pairs into ``HTTPTransaction``s.
/// Called synchronously from `URLProtocol` callbacks on arbitrary threads.
final class NetworkRecorder: Sendable {
    static let shared = NetworkRecorder()
    static let redactedPlaceholder = HTTPHeader.redactedValue

    private struct Settings {
        var isEnabled = false
        var maximumBodySize = 1024 * 1024
        var redactedHeaders: Set<String> = []
    }

    /// Up to 1,000 requests or 64 MB of captured bodies, whichever comes first — an
    /// image-heavy app must not grow the debug buffer into gigabytes.
    let transactions = ChangeBuffer<HTTPTransaction>(capacity: 1_000, maximumCost: 64 * 1024 * 1024) { transaction in
        (transaction.requestBody?.data.count ?? 0) + (transaction.responseBody?.data.count ?? 0) + 1_024
    }
    private let settings = OSAllocatedUnfairLock(initialState: Settings())

    var isEnabled: Bool { settings.withLock { $0.isEnabled } }
    var maximumBodySize: Int { settings.withLock { $0.maximumBodySize } }

    func configure(isEnabled: Bool, maximumBodySize: Int? = nil, redactedHeaders: Set<String>? = nil) {
        settings.withLock { settings in
            settings.isEnabled = isEnabled
            if let maximumBodySize { settings.maximumBodySize = maximumBodySize }
            if let redactedHeaders { settings.redactedHeaders = Set(redactedHeaders.map { $0.lowercased() }) }
        }
    }

    /// - Parameters:
    ///   - bodyPrefix: at most `maximumBodySize` bytes of the request body.
    ///   - bodySize: the full body size.
    ///   - mockRuleID: the rule answering instead of the network, if any.
    func begin(_ request: URLRequest, bodyPrefix: Data?, bodySize: Int, mockRuleID: UUID? = nil) -> UUID {
        let transaction = HTTPTransaction(
            url: request.url?.absoluteString ?? "",
            method: request.httpMethod ?? "GET",
            requestHeaders: headers(request.allHTTPHeaderFields ?? [:]),
            requestBody: bodyPrefix.map {
                HTTPBody(data: $0, totalSize: bodySize, contentType: request.value(forHTTPHeaderField: "Content-Type"))
            },
            mockRuleID: mockRuleID
        )
        transactions.upsert(transaction)
        return transaction.id
    }

    func receive(_ id: UUID, response: URLResponse) {
        let headers = (response as? HTTPURLResponse).map { self.headers($0.allHeaderFields) } ?? []
        transactions.update(id) { transaction in
            if let http = response as? HTTPURLResponse {
                transaction.statusCode = http.statusCode
                transaction.responseHeaders = headers
            }
            if let url = response.url?.absoluteString, url != transaction.url {
                // Redirects are followed internally; keep the URL the app asked for.
                transaction.responseHeaders.append(HTTPHeader(name: "X-Lantern-Final-URL", value: url))
            }
        }
    }

    /// - Parameters:
    ///   - bodyPrefix: the first `maximumBodySize` bytes of the response.
    ///   - bodySize: everything received.
    func finish(_ id: UUID, bodyPrefix: Data, bodySize: Int, mimeType: String?, error: (any Error)?) {
        let body = bodySize == 0 ? nil : HTTPBody(data: bodyPrefix, totalSize: bodySize, contentType: mimeType)
        transactions.update(id) { transaction in
            transaction.duration = Date.now.timeIntervalSince(transaction.startDate)
            transaction.responseBody = body
            if let error {
                transaction.state = .failed
                transaction.errorDescription = error.localizedDescription
            } else {
                transaction.state = .completed
            }
        }
    }

    /// A 3xx the URL loading system followed. The hop ends here, successfully, with whatever
    /// of the 3xx body had arrived; the next hop is recorded as its own transaction.
    func finishRedirect(_ id: UUID, to url: URL?, bodyPrefix: Data, bodySize: Int, mimeType: String?) {
        let body = bodySize == 0 ? nil : HTTPBody(data: bodyPrefix, totalSize: bodySize, contentType: mimeType)
        transactions.update(id) { transaction in
            transaction.duration = Date.now.timeIntervalSince(transaction.startDate)
            transaction.responseBody = body ?? transaction.responseBody
            transaction.state = .completed
            transaction.errorDescription = nil
            transaction.redirectedTo = url?.absoluteString
        }
    }

    func headers(_ fields: [AnyHashable: Any]) -> [HTTPHeader] {
        let redacted = settings.withLock { $0.redactedHeaders }
        return fields
            .map { key, value in
                let name = "\(key)"
                return HTTPHeader(name: name, value: redacted.contains(name.lowercased()) ? Self.redactedPlaceholder : "\(value)")
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func headers(_ fields: [String: String]) -> [HTTPHeader] {
        headers(fields as [AnyHashable: Any])
    }
}
