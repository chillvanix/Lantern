//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import LanternMCP
import Testing

/// The tools that read and change response mock rules.
@Suite("MCP mock tools", .timeLimit(.minutes(1)))
@MainActor
struct MockToolTests {
    let session = FakeSession()
    let inspector: FakeInspector
    let harness: ServerHarness

    init() {
        inspector = FakeInspector(sessions: [session])
        harness = ServerHarness(inspector: inspector)
    }

    @Test func mocksLifecycle() async throws {
        let added = await harness.call("mocks_add", [
            "url_pattern": "https://api.test/menu*", "method": "GET", "status": 503, "body": #"{"error":"down"}"#,
            "headers": [["name": "Retry-After", "value": "5"]], "delay_seconds": 1.5,
        ])
        #expect(!added.isError, "\(added.text)")
        #expect(added["app_id"] == "coffee.brew", "the connected app's id is used when none is given")
        let ruleID = try #require(added["rule"]?["rule_id"]?.string)
        let stored = try #require(inspector.mocks.rules(for: "coffee.brew").first)
        #expect(stored.method == "GET" && stored.statusCode == 503 && stored.delay == 1.5)
        #expect(
            stored.headers == [HTTPHeader(name: "Retry-After", value: "5"), HTTPHeader(name: "Content-Type", value: "application/json")],
            "normalised by the host's store: a JSON body gets its type"
        )

        let updated = await harness.call("mocks_update", ["rule_id": .string(ruleID), "status": 200, "method": nil])
        #expect(updated["rule"]?["status"] == 200)
        #expect(updated["rule"]?["method"] == .null, "null means any method")
        #expect(inspector.mocks.rules(for: "coffee.brew").first?.body == Data(#"{"error":"down"}"#.utf8), "fields not given stay")

        let disabled = await harness.call("mocks_set_enabled", ["all_rules": true, "enabled": false])
        #expect(disabled["rules"]?.array.first?["enabled"] == false)

        let listed = await harness.call("mocks_list", ["app_id": "coffee.brew"])
        #expect(listed["rules"]?.array.count == 1)

        let stranger = UUID().uuidString
        let removed = await harness.call("mocks_remove", ["rule_ids": [.string(ruleID), .string(stranger)]])
        #expect(removed["removed"] == [.string(ruleID)])
        #expect(removed["not_found"] == [.string(stranger)])
        #expect(inspector.mocks.rules(for: "coffee.brew").isEmpty)
    }

    /// "Added" alone would leave an agent wondering why the app still reaches the network.
    @Test func mockAnswersSayWhetherAnAppUsesThem() async {
        let live = await harness.call("mocks_add", ["url_pattern": "*"])
        #expect(live["applied_to_sessions"] == [.string(session.id.uuidString)] && live["note"] == .null)

        session.info?.capabilities = nil
        session.info?.sdkVersion = "0.4.1"
        let old = await harness.call("mocks_add", ["url_pattern": "*"])
        #expect(old["applied_to_sessions"] == [] && old["note"]?.string?.contains("0.4.1") == true)

        let absent = await harness.call("mocks_add", ["url_pattern": "*", "app_id": "not.running"])
        #expect(absent["note"]?.string?.contains("No running copy") == true)
    }

    /// Clients fill in a schema's defaults; for a change they'd reset fields no one mentioned.
    @Test func changingARuleSuggestsNoDefaults() async throws {
        let tools = await harness.request("tools/list")["result"]?["tools"]?.array ?? []
        let update = try #require(tools.first { $0["name"] == "mocks_update" }?["inputSchema"]?["properties"]?["status"])
        let add = try #require(tools.first { $0["name"] == "mocks_add" }?["inputSchema"]?["properties"]?["status"])
        #expect(update["default"] == nil && add["default"] == 200)

        let rule = MockRule(urlPattern: "*", headers: [HTTPHeader(name: "X-Kept", value: "yes")])
        inspector.mocks.save(rule, for: "coffee.brew")
        _ = await harness.call("mocks_update", ["rule_id": .string(rule.id.uuidString), "headers": nil, "status": 201])
        #expect(inspector.mocks.rules(for: "coffee.brew").first?.headers == rule.headers)
    }

    /// The result cap only refuses a result after the tool ran, so tools that change rules
    /// return small results whatever the bodies hold.
    @Test func mockResultsStaySmall() async throws {
        let body = String(repeating: "x", count: 600_000)
        let added = await harness.call("mocks_add", ["url_pattern": "https://api.test/big", "body": .string(body)])
        #expect(!added.isError, "\(added.text)")
        #expect(added["rule"]?["body"] == nil && added["rule"]?["headers"] == nil)
        #expect(added["rule"]?["body_bytes"] == 600_000)

        let disabled = await harness.call("mocks_set_enabled", ["all_rules": true, "enabled": false])
        #expect(disabled["rules"]?.array.first == [
            "rule_id": .string(try #require(added["rule"]?["rule_id"]?.string)), "enabled": false, "name": "",
        ])

        inspector.mocks.save(MockRule(urlPattern: "https://api.test/second"), for: "coffee.brew")
        let listed = await harness.call("mocks_list", ["limit": 1, "max_body_bytes": 10])
        #expect(listed["total_rules"] == 2 && listed["returned"] == 1)
        #expect(listed["rules"]?.array.first?["body"]?["returned_bytes"] == 10)
        #expect(listed["rules"]?.array.first?["body"]?["size"] == 600_000)
    }

    @Test func aRuleListTooLargeToSendIsRefused() async {
        let body = String(repeating: "x", count: 800_000)
        let reply = await harness.call("mocks_add", ["url_pattern": "https://api.test/huge", "body": .string(body)])
        #expect(reply.isError && reply.text.contains("No rule was changed"))
        #expect(inspector.mocks.rules(for: "coffee.brew").isEmpty)
    }

    @Test func mockValidationIsTheHosts() async {
        let reply = await harness.call("mocks_add", ["url_pattern": ""])
        #expect(reply.isError && reply.text == "The URL pattern is empty.")
        let both = await harness.call("mocks_add", ["url_pattern": "*", "body": "a", "body_base64": "YQ=="])
        #expect(both.isError && both.text.contains("either body or body_base64"))
    }

    /// A rule saved before validation existed must not leave the list half changed.
    @Test func setEnabledChangesAllRulesOrNone() async {
        let valid = MockRule(isEnabled: true, urlPattern: "https://api.test/a")
        let invalid = MockRule(isEnabled: true, urlPattern: "https://api.test/b", statusCode: 42)
        inspector.mocks.save(valid, for: "coffee.brew")
        inspector.mocks.save(invalid, for: "coffee.brew")

        let reply = await harness.call("mocks_set_enabled", ["all_rules": true, "enabled": false])

        #expect(reply.isError && reply.text.contains(invalid.id.uuidString) && reply.text.contains("No rule was changed"))
        #expect(inspector.mocks.rules(for: "coffee.brew").allSatisfy { $0.isEnabled })
    }
}
