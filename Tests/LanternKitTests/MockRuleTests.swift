//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternKit

@Suite("Mock rule matching")
struct MockRuleTests {
    private func matches(_ pattern: String, _ url: String, method: String? = nil, requestMethod: String = "GET") -> Bool {
        MockRule(method: method, urlPattern: pattern).matches(method: requestMethod, url: url)
    }

    @Test func exactURLs() {
        #expect(matches("https://api.example.com/todos", "https://api.example.com/todos"))
        #expect(!matches("https://api.example.com/todos", "https://api.example.com/todos/1"))
        #expect(matches("HTTPS://API.example.com/Todos", "https://api.example.com/todos"))
    }

    @Test func wildcards() {
        #expect(matches("https://api.example.com/users/*", "https://api.example.com/users/42"))
        #expect(matches("https://api.example.com/users/*", "https://api.example.com/users/"))
        #expect(!matches("https://api.example.com/users/*", "https://api.example.com/users"))
        #expect(matches("*/users/*/orders", "https://api.example.com/v2/users/7/orders"))
        #expect(matches("*", "https://anything.test/at/all?x=1"))
        #expect(matches("https://*.example.com/*", "https://cdn.example.com/a.png"))
        #expect(!matches("https://*.example.com/*", "https://example.org/a.png"))
    }

    @Test func theQueryIsIgnoredUnlessThePatternHasOne() {
        #expect(matches("https://api.example.com/todos", "https://api.example.com/todos?_limit=5"))
        #expect(matches("https://api.example.com/todos?_limit=*", "https://api.example.com/todos?_limit=5"))
        #expect(!matches("https://api.example.com/todos?_limit=10", "https://api.example.com/todos?_limit=5"))
        #expect(matches("https://api.example.com/page", "https://api.example.com/page#section"))
    }

    @Test func methods() {
        #expect(matches("https://a.test/x", "https://a.test/x", method: "post", requestMethod: "POST"))
        #expect(!matches("https://a.test/x", "https://a.test/x", method: "POST", requestMethod: "GET"))
        #expect(matches("https://a.test/x", "https://a.test/x", method: nil, requestMethod: "DELETE"))
    }

    @Test func disabledAndEmptyRulesNeverMatch() {
        #expect(!MockRule(isEnabled: false, urlPattern: "*").matches(method: "GET", url: "https://a.test"))
        #expect(!MockRule(urlPattern: "  ").matches(method: "GET", url: "https://a.test"))
    }

    @Test func manyStarsStayFast() {
        let pattern = String(repeating: "*a", count: 40) + "b"
        let text = String(repeating: "a", count: 2_000)
        let clock = ContinuousClock()
        let elapsed = clock.measure { _ = matches(pattern, text) }
        #expect(elapsed < .seconds(1))
    }

    @Test func rulesSurviveTheWire() throws {
        let rule = MockRule(name: "Empty cart", method: "GET", urlPattern: "https://a.test/cart", statusCode: 204,
                            headers: [HTTPHeader(name: "X", value: "1")], body: Data([0, 1, 2]), delay: 1.5)
        let message = NetworkChannel.HostMessage.setMocks([rule])
        let decoded = try WireCoding.decoder.decode(NetworkChannel.HostMessage.self, from: WireCoding.encoder.encode(message))
        guard case .setMocks(let rules) = decoded else { Issue.record("wrong case"); return }
        #expect(rules == [rule])
    }
}
