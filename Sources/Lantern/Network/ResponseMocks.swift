//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import os

/// The mock rules the host sent. ``LanternURLProtocol`` asks it about every request it
/// intercepts, on the protocol's client thread, so lookups take a lock and nothing more.
final class ResponseMocks: Sendable {
    static let shared = ResponseMocks()

    private let rules = OSAllocatedUnfairLock(initialState: [MockRule]())

    var all: [MockRule] { rules.withLock { $0 } }

    /// Replaces every rule. Host data is untrusted: statuses and delays are clamped to what
    /// `HTTPURLResponse` and a debugging session can take.
    func replace(with newRules: [MockRule]) {
        let sanitized = newRules.map { rule in
            var rule = rule
            rule.statusCode = min(max(rule.statusCode, 100), 599)
            rule.delay = rule.delay.isFinite ? min(max(rule.delay, 0), MockRule.maximumDelay) : 0
            return rule
        }
        rules.withLock { $0 = sanitized }
    }

    func removeAll() {
        rules.withLock { $0 = [] }
    }

    func match(_ request: URLRequest) -> MockRule? {
        guard let url = request.url?.absoluteString else { return nil }
        let method = request.httpMethod ?? "GET"
        // Match outside the lock: globbing every rule needn't block a host's `replace`.
        return all.firstMatch(method: method, url: url)
    }

    /// The response a rule answers with. `Content-Length` is filled in unless the rule sets it.
    static func response(for rule: MockRule, url: URL) -> HTTPURLResponse? {
        var fields: [String: String] = [:]
        for header in rule.headers where !header.name.trimmingCharacters(in: .whitespaces).isEmpty {
            fields[header.name] = header.value
        }
        if !fields.keys.contains(where: { $0.caseInsensitiveCompare("Content-Length") == .orderedSame }) {
            fields["Content-Length"] = "\(rule.body.count)"
        }
        return HTTPURLResponse(url: url, statusCode: rule.statusCode, httpVersion: "HTTP/1.1", headerFields: fields)
    }
}
