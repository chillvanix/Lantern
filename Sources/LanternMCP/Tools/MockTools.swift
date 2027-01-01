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

    /// Longest body returned per rule by default when listing rules; a rule's body can be up
    /// to the 1 MB message limit.
    static let bodyLimit = 4_096
    static let maximumBodyLimit = 65_536
    /// Rules returned by default when listing.
    static let ruleLimit = 50

    private static let appID = Schema.string(
        "App id (bundle id) whose rules to use. Omit to use the app of session_id, or of the only connected app."
    )

    /// The rule's fields as arguments. Their defaults are a new rule's: stated for a change, a
    /// client that fills defaults in would reset the fields it wasn't asked to touch.
    private static func ruleFields(isNew: Bool) -> [String: JSONValue] {
        [
            "name": Schema.string("Optional label shown in Lantern's list."),
            "method": Schema.anyOf(["string", "null"], "HTTP method to match, e.g. GET; null for any method\(isNew ? ", as when omitted" : "")."),
            "url_pattern": Schema.string(
                "URL to match; * matches any run of characters (https://api.example.com/users/*). Without a ? the query string "
                    + "is ignored. Case-insensitive."
            ),
            "status": Schema.integer("Status code to answer with.", minimum: 100, maximum: 599, default: isNew ? 200 : nil),
            "headers": Schema.array(of: Schema.header, "Response headers. A JSON body without Content-Type gets application/json."),
            "body": Schema.string("Response body as text."),
            "body_base64": Schema.string("Response body as base64, for binary bodies. Use either body or body_base64."),
            "delay_seconds": Schema.number("Seconds to wait before answering, to try loading states.", minimum: 0, maximum: MockRule.maximumDelay),
            "enabled": Schema.boolean("Whether the rule is used.", default: isNew ? true : nil),
        ]
    }

    static let list = Tool(
        name: "mocks_list",
        title: "List mock rules",
        description: """
            An app's response mock rules in the order they're tried: the first `limit` of them, each body cut \
            at max_body_bytes ("truncated": true says so).
            """,
        inputSchema: Schema.object([
            "app_id": appID,
            "session_id": Schema.sessionID,
            "limit": Schema.integer("Most rules to return, from the top of the list.", minimum: 1, maximum: 500, default: ruleLimit),
            "max_body_bytes": Schema.integer(
                "Longest body to return, per rule.", minimum: 0, maximum: maximumBodyLimit, default: bodyLimit
            ),
        ]),
        annotations: .readOnly
    ) { call in
        let app = try call.appID()
        let limit = try call.arguments.integer("limit", in: 1...500) ?? ruleLimit
        let bodyLimit = try call.arguments.integer("max_body_bytes", in: 0...maximumBodyLimit) ?? bodyLimit
        let rules = call.inspector.mockRules(forApp: app)
        return [
            "app_id": .string(app),
            "total_rules": .integer(rules.count),
            "returned": .integer(min(rules.count, limit)),
            "rules": .array(rules.prefix(limit).map { rule($0, bodyLimit: bodyLimit) }),
        ]
    }

    static let add = Tool(
        name: "mocks_add",
        title: "Add a mock rule",
        description: """
            Adds a rule at the end of the app's list and sends the list to its connected sessions. \
            Matching requests are then answered by the rule; their network_list rows carry its mock_rule_id. \
            applied_to_sessions names the sessions that have it now; note says why when there are none.
            """,
        inputSchema: Schema.object(
            ruleFields(isNew: true).merging(["app_id": appID, "session_id": Schema.sessionID]) { $1 },
            required: ["url_pattern"]
        ),
        annotations: .additive(idempotent: false)
    ) { call in
        let app = try call.appID()
        var draft = MockRule(urlPattern: "")
        try apply(call.arguments, to: &draft)
        let saved = summary(try save(draft, forApp: app, in: call))
        return .object(["app_id": .string(app), "rule": saved].merging(reach(ofApp: app, in: call)) { $1 })
    }

    static let update = Tool(
        name: "mocks_update",
        title: "Update a mock rule",
        description: "Changes the given fields of a rule and leaves the others as they are. Its place in the list stays.",
        inputSchema: Schema.object(
            ruleFields(isNew: false).merging([
                "app_id": appID, "session_id": Schema.sessionID, "rule_id": Schema.string("Rule id from mocks_list."),
            ]) { $1 },
            required: ["rule_id"]
        ),
        annotations: .destructive(idempotent: true)
    ) { call in
        let app = try call.appID()
        var draft = try find(try call.arguments.requiredUUID("rule_id"), in: call.inspector.mockRules(forApp: app), app: app)
        try apply(call.arguments, to: &draft)
        let saved = summary(try save(draft, forApp: app, in: call))
        return .object(["app_id": .string(app), "rule": saved].merging(reach(ofApp: app, in: call)) { $1 })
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
        let changes = saved.map { rule -> JSONValue in ["rule_id": .init(rule.id), "enabled": .bool(rule.isEnabled), "name": .string(rule.name)] }
        return .object(["app_id": .string(app), "rules": .array(changes)].merging(reach(ofApp: app, in: call)) { $1 })
    }

    // MARK: - Helpers

    /// Saves one rule through the host's checks; returns it as stored.
    @MainActor private static func save(_ draft: MockRule, forApp app: String, in call: ToolCall) throws -> MockRule {
        guard let saved = try call.inspector.saveMockRules([draft], forApp: app).first else {
            throw ToolError("Lantern didn't save the rule.")
        }
        return saved
    }

    /// Which running copies of the app have its rules now, and why none has when that's so: a rule
    /// that is saved but not used yet would otherwise look like one that doesn't match.
    @MainActor private static func reach(ofApp app: String, in call: ToolCall) -> [String: JSONValue] {
        let connected = call.inspector.inspectedSessions.filter { $0.info?.bundleID == app && $0.state == .connected }
        let applied = connected.filter { $0.info?.capabilities?.contains(AppCapability.responseMocks) == true }
        let note: String? = if !applied.isEmpty {
            nil
        } else if let old = connected.first?.info {
            "Saved, but not used: \(old.appName) has the Lantern SDK \(old.sdkVersion), and mocks need 0.5 or later."
        } else {
            "Saved. No running copy of \(app) is connected; the rules apply once one is."
        }
        return ["applied_to_sessions": .array(applied.map { .init($0.id) }), "note": .init(note)]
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
        if let value = arguments.value("headers") { rule.headers = try headers(value) }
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

    private static func headers(_ value: JSONValue) throws -> [HTTPHeader] {
        guard case .array(let items) = value else { throw ToolError("`headers` must be an array of {\"name\", \"value\"} objects.") }
        return try items.map { item in
            guard case .string(let name)? = item["name"], case .string(let value)? = item["value"], !name.isEmpty else {
                throw ToolError("Each header needs a non-empty string `name` and a string `value`; got \(item.jsonString()).")
            }
            return HTTPHeader(name: name, value: value)
        }
    }

    /// A rule in full, its body cut at `bodyLimit` bytes.
    static func rule(_ rule: MockRule, bodyLimit: Int) -> JSONValue {
        var fields = summaryFields(rule)
        fields["body_bytes"] = nil // The body's own `size` says it.
        fields["headers"] = Output.headers(rule.headers)
        fields["body"] = .object(Output.bytes(rule.body, limit: bodyLimit))
        return .object(fields)
    }

    /// A rule as the tools that change one return it: what it matches and answers with, but
    /// not its headers and body, which the caller just sent (and which can be large).
    static func summary(_ rule: MockRule) -> JSONValue {
        .object(summaryFields(rule))
    }

    private static func summaryFields(_ rule: MockRule) -> [String: JSONValue] {
        [
                "rule_id": .init(rule.id),
                "enabled": .bool(rule.isEnabled),
                "name": .string(rule.name),
                "method": .init(rule.method),
                "url_pattern": .string(rule.urlPattern),
                "status": .integer(rule.statusCode),
                "body_bytes": .integer(rule.body.count),
                "delay_seconds": .double(rule.delay),
        ]
    }
}
