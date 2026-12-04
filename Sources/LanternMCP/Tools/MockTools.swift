//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Response mocks: rules that answer matching requests inside the app instead of the
/// network. Rules belong to an app (by app id), apply to every launch of it, and are tried in
/// order; the first enabled match wins.
enum MockTools {
    static let all = [list, add, update, remove, setEnabled]

    /// Longest body returned when listing rules; a rule's body can be up to the 1 MB message limit.
    static let bodyLimit = 16_384

    private static let appID = Schema.string(
        "App id (bundle id or Android application id) whose rules to use. Omit to use the app of session_id, or of the only connected app."
    )

    private static let ruleFields: [String: JSONValue] = [
        "name": Schema.string("Optional label shown in Lantern's list."),
        "method": Schema.string("HTTP method to match, e.g. GET. Omit or null for any method."),
        "url_pattern": Schema.string(
            "URL to match; * matches any run of characters (https://api.example.com/users/*). Without a ? the query string "
                + "is ignored. Case-insensitive."
        ),
        "status": Schema.integer("Status code to answer with.", minimum: 100, maximum: 599, default: 200),
        "headers": Schema.array(of: Schema.header, "Response headers. A JSON body without Content-Type gets application/json."),
        "body": Schema.string("Response body as text."),
        "body_base64": Schema.string("Response body as base64, for binary bodies. Use either body or body_base64."),
        "delay_seconds": Schema.number("Seconds to wait before answering, to try loading states.", minimum: 0, maximum: MockRule.maximumDelay),
        "enabled": Schema.boolean("Whether the rule is used.", default: true),
    ]

    static let list = Tool(
        name: "mocks_list",
        title: "List mock rules",
        description: "An app's response mock rules in the order they're tried. Bodies over 16 KB are cut (\"truncated\": true).",
        inputSchema: Schema.object(["app_id": appID, "session_id": Schema.sessionID]),
        annotations: .readOnly
    ) { call in
        let app = try call.appID()
        return ["app_id": .string(app), "rules": .array(call.inspector.mockRules(forApp: app).map(rule))]
    }

    static let add = Tool(
        name: "mocks_add",
        title: "Add a mock rule",
        description: """
            Adds a rule at the end of the app's list and sends the list to its connected sessions. \
            Matching requests are then answered by the rule; their network_list rows carry its mock_rule_id.
            """,
        inputSchema: Schema.object(
            ruleFields.merging(["app_id": appID, "session_id": Schema.sessionID]) { $1 },
            required: ["url_pattern"]
        ),
        annotations: .additive(idempotent: false)
    ) { call in
        let app = try call.appID()
        var draft = MockRule(urlPattern: "")
        try apply(call.arguments, to: &draft)
        return ["app_id": .string(app), "rule": rule(try save(draft, forApp: app, in: call))]
    }

    static let update = Tool(
        name: "mocks_update",
        title: "Update a mock rule",
        description: "Changes the given fields of a rule and leaves the others as they are. Its place in the list stays.",
        inputSchema: Schema.object(
            ruleFields.merging([
                "app_id": appID, "session_id": Schema.sessionID, "rule_id": Schema.string("Rule id from mocks_list."),
            ]) { $1 },
            required: ["rule_id"]
        ),
        annotations: .destructive(idempotent: true)
    ) { call in
        let app = try call.appID()
        var draft = try find(try call.arguments.requiredUUID("rule_id"), in: call.inspector.mockRules(forApp: app), app: app)
        try apply(call.arguments, to: &draft)
        return ["app_id": .string(app), "rule": rule(try save(draft, forApp: app, in: call))]
    }

    static let remove = Tool(
        name: "mocks_remove",
        title: "Remove mock rules",
        description: "Deletes rules from the app's list. Ids that aren't in it are reported, not treated as errors.",
        inputSchema: Schema.object([
            "app_id": appID,
            "session_id": Schema.sessionID,
            "rule_ids": Schema.array(of: Schema.string("Rule id."), "Rules to delete.", minimumCount: 1),
        ], required: ["rule_ids"]),
        annotations: .destructive(idempotent: true)
    ) { call in
        let app = try call.appID()
        let ids = try call.arguments.uuids("rule_ids") ?? []
        let existing = Set(call.inspector.mockRules(forApp: app).map(\.id))
        call.inspector.deleteMockRules(Set(ids), forApp: app)
        return [
            "app_id": .string(app),
            "removed": .array(ids.filter(existing.contains).map { .init($0) }),
            "not_found": .array(ids.filter { !existing.contains($0) }.map { .init($0) }),
        ]
    }

    static let setEnabled = Tool(
        name: "mocks_set_enabled",
        title: "Enable or disable mock rules",
        description: "Turns rules on or off without deleting them. Pass all_rules: true instead of rule_ids for the whole list.",
        inputSchema: Schema.object([
            "app_id": appID,
            "session_id": Schema.sessionID,
            "rule_ids": Schema.array(of: Schema.string("Rule id."), "Rules to change.", minimumCount: 1),
            "all_rules": Schema.boolean("Change every rule of the app.", default: false),
            "enabled": Schema.boolean("true to use the rules, false to keep them unused."),
        ], required: ["enabled"]),
        annotations: .additive(idempotent: true)
    ) { call in
        let app = try call.appID()
        let isEnabled = try call.arguments.requiredBool("enabled")
        let rules = call.inspector.mockRules(forApp: app)
        let targets: [MockRule]
        if try call.arguments.bool("all_rules") == true {
            targets = rules
        } else {
            guard let ids = try call.arguments.uuids("rule_ids"), !ids.isEmpty else {
                throw ToolError("Pass rule_ids, or all_rules: true.")
            }
            targets = try ids.map { try find($0, in: rules, app: app) }
        }
        let changed = targets.map { target in
            var changed = target
            changed.isEnabled = isEnabled
            return changed
        }
        let saved = try call.inspector.saveMockRules(changed, forApp: app)
        return ["app_id": .string(app), "rules": .array(saved.map(rule))]
    }

    // MARK: - Helpers

    /// Saves one rule through the host's checks; returns it as stored.
    @MainActor private static func save(_ draft: MockRule, forApp app: String, in call: ToolCall) throws -> MockRule {
        guard let saved = try call.inspector.saveMockRules([draft], forApp: app).first else {
            throw ToolError("Lantern didn't save the rule.")
        }
        return saved
    }

    private static func find(_ id: UUID, in rules: [MockRule], app: String) throws -> MockRule {
        guard let rule = rules.first(where: { $0.id == id }) else {
            throw ToolError("\(app) has no mock rule \(id.uuidString); mocks_list shows its rules.")
        }
        return rule
    }

    /// Copies the fields present in the arguments onto a rule. Validation of the result is the
    /// host's (the same checks as its editor), done when the rule is saved.
    private static func apply(_ arguments: ToolArguments, to rule: inout MockRule) throws {
        if let name = try arguments.string("name") { rule.name = name }
        if arguments.contains("method") { rule.method = try arguments.string("method") }
        if let pattern = try arguments.string("url_pattern") { rule.urlPattern = pattern }
        if let status = try arguments.integer("status", in: 100...599) { rule.statusCode = status }
        if let delay = try arguments.number("delay_seconds", in: 0...MockRule.maximumDelay) { rule.delay = delay }
        if let isEnabled = try arguments.bool("enabled") { rule.isEnabled = isEnabled }
        if arguments.contains("headers") { rule.headers = try headers(arguments.value("headers")) }
        switch (try arguments.string("body"), try arguments.string("body_base64")) {
        case (.some, .some):
            throw ToolError("Pass either body or body_base64, not both.")
        case (let text?, nil):
            rule.body = Data(text.utf8)
        case (nil, let base64?):
            guard let data = Data(base64Encoded: base64) else { throw ToolError("`body_base64` isn't valid base64.") }
            rule.body = data
        case (nil, nil):
            break
        }
    }

    private static func headers(_ value: JSONValue?) throws -> [HTTPHeader] {
        guard let value else { return [] }
        guard case .array(let items) = value else { throw ToolError("`headers` must be an array of {\"name\", \"value\"} objects.") }
        return try items.map { item in
            guard case .string(let name)? = item["name"], case .string(let value)? = item["value"], !name.isEmpty else {
                throw ToolError("Each header needs a non-empty string `name` and a string `value`; got \(item.jsonString()).")
            }
            return HTTPHeader(name: name, value: value)
        }
    }

    static func rule(_ rule: MockRule) -> JSONValue {
        [
            "rule_id": .init(rule.id),
            "enabled": .bool(rule.isEnabled),
            "name": .string(rule.name),
            "method": .init(rule.method),
            "url_pattern": .string(rule.urlPattern),
            "status": .integer(rule.statusCode),
            "headers": Output.headers(rule.headers),
            "body": .object(Output.bytes(rule.body, limit: bodyLimit)),
            "delay_seconds": .double(rule.delay),
        ]
    }
}
