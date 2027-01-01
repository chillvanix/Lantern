//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// The app's key-value preferences: `UserDefaults` on Apple platforms, where a *suite* is a
/// named store (an App Group, say) and an omitted suite is `UserDefaults.standard`.
enum DefaultsTools {
    static let all = [list, get, set, remove]

    /// Entries in one answer; preference stores are small, but an app can abuse them.
    static let entryLimit = 500
    /// Longest string or data value returned by default, in bytes; an app can keep a whole
    /// cached response in a default.
    static let valueLimit = 16_384
    static let maximumValueLimit = 262_144
    /// Most string and data bytes in one answer, all values together. As base64 (data is a
    /// third larger) they still fit a result (1 MB).
    static let answerBudget = 393_216
    /// How long the answer listing every key of a suite may get by default, in bytes of JSON: about
    /// ten thousand tokens. Keys that don't fit are named, for reading one by one.
    static let listBudget = 40_960
    static let maximumListBudget = 786_432

    private static let suite = Schema.string("Suite name from defaults_list. Omit for the app's standard defaults.")

    static let list = Tool(
        name: "defaults_list",
        title: "List defaults suites",
        description: """
            Lists the app's defaults suites: the standard one (no name) with its key count, and \
            named suites such as App Groups.
            """,
        inputSchema: Schema.object(["session_id": Schema.sessionID]),
        annotations: .readOnly
    ) { call in
        let standard = try await call.session().fetchDefaults(suite: nil)
        let standardSuite: JSONValue = ["suite": nil, "is_standard": true, "keys": .integer(standard.entries.count)]
        let named = standard.availableSuites.map { name -> JSONValue in
            ["suite": .string(name), "is_standard": false, "keys": nil]
        }
        return ["suites": .array([standardSuite] + named)]
    }

    static let get = Tool(
        name: "defaults_get",
        title: "Read defaults",
        description: """
            Reads one key, or every key of a suite. Values are typed: {"type": "string" | "integer" | \
            "double" | "bool" | "date" | "data" | "array" | "dictionary", "value": …}; dates are ISO 8601, \
            data is base64, and the members of an array or dictionary are typed values too. A string or \
            data value over max_value_bytes is cut and says so ("truncated": true, with "size" and \
            "returned_bytes"); value_truncated says whether anything in an entry's value was cut. When a suite \
            doesn't fit in max_total_bytes, "omitted_keys" names the keys left out: read those by key.
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "suite": suite,
            "key": Schema.string("Exact key to read. Omit to read every key."),
            "prefix": Schema.string("Only keys starting with this text (case-sensitive). Ignored when key is given."),
            "max_value_bytes": Schema.integer(
                "Longest string or data value to return, in bytes.", minimum: 0, maximum: maximumValueLimit, default: valueLimit
            ),
            "max_total_bytes": Schema.integer(
                "Longest answer when reading every key, in bytes of JSON.", minimum: 1_024, maximum: maximumListBudget, default: listBudget
            ),
        ]),
        annotations: .readOnly
    ) { call in
        let suiteName = try call.arguments.string("suite")
        let valueLimit = try call.arguments.integer("max_value_bytes", in: 0...maximumValueLimit) ?? valueLimit
        let snapshot = try await call.session().fetchDefaults(suite: suiteName)
        var cut = ValueCut(valueLimit: valueLimit)
        if let key = try call.arguments.string("key") {
            guard let entry = snapshot.entries.first(where: { $0.key == key }) else {
                throw ToolError("The key \"\(key)\" isn't set in \(describe(suiteName)). defaults_get without a key lists every key.")
            }
            return entry.value.typedEntry(key: key, suite: suiteName, cut: &cut)
        }
        let prefix = try call.arguments.string("prefix") ?? ""
        let entries = snapshot.entries.filter { $0.key.hasPrefix(prefix) }
        let budget = try call.arguments.integer("max_total_bytes", in: 1_024...maximumListBudget) ?? listBudget
        var returned: [JSONValue] = []
        var omitted: [String] = []
        var size = 0
        for entry in entries.prefix(entryLimit) {
            var attempt = cut
            let value = typed(entry.value, cut: &attempt)
            let json: JSONValue = ["key": .string(entry.key), "value": value, "value_truncated": .bool(attempt.takeIsCut())]
            let length = json.jsonString().utf8.count + 1
            // One large value is left out; the small ones after it still fit.
            guard size + length <= budget else {
                omitted.append(entry.key)
                continue
            }
            size += length
            cut = attempt
            returned.append(json)
        }
        return [
            "suite": .init(suiteName),
            "total_keys": .integer(entries.count),
            "truncated": .bool(returned.count < entries.count),
            "entries": .array(returned),
            "omitted_keys": .init(omitted),
        ]
    }

    static let set = Tool(
        name: "defaults_set",
        title: "Write a default",
        description: """
            Sets a key to a typed value in the running app, and returns it once the app confirms. \
            Overwrites any existing value. The app must be connected.
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "suite": suite,
            "key": Schema.string("Key to set."),
            "value": Schema.object([
                "type": Schema.string("The value's type.", oneOf: PlistValue.Kind.allCases.map(\.rawValue)),
                "value": Schema.anyOf(
                    ["string", "number", "integer", "boolean", "array", "object"],
                    "The value: a string, number or boolean for scalars; ISO 8601 text for a date; base64 text for "
                        + "data; for an array, a JSON array of typed values; for a dictionary, a JSON object of typed values."
                ),
            ], required: ["type", "value"]),
        ], required: ["key", "value"]),
        annotations: .destructive(idempotent: true)
    ) { call in
        let suiteName = try call.arguments.string("suite")
        let key = try call.arguments.requiredString("key")
        let value = try plistValue(from: call.arguments.value("value"))
        let snapshot = try await call.session().writeDefault(key, to: value, suite: suiteName)
        let stored = snapshot.entries.first { $0.key == key }?.value ?? value
        var cut = ValueCut(valueLimit: valueLimit)
        return stored.typedEntry(key: key, suite: suiteName, cut: &cut)
    }

    static let remove = Tool(
        name: "defaults_remove",
        title: "Remove a default",
        description: "Removes a key from the running app's defaults. Removing a key that isn't set does nothing.",
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "suite": suite,
            "key": Schema.string("Key to remove."),
        ], required: ["key"]),
        annotations: .destructive(idempotent: true)
    ) { call in
        let suiteName = try call.arguments.string("suite")
        let key = try call.arguments.requiredString("key")
        let removed = try await call.session().deleteDefault(key, suite: suiteName)
        return ["suite": .init(suiteName), "key": .string(key), "removed": .bool(removed)]
    }

    private static func describe(_ suite: String?) -> String {
        suite.map { "the suite \"\($0)\"" } ?? "the standard defaults"
    }

    // MARK: - Values

    /// `{"type": …, "value": …}`, members of arrays and dictionaries included: the type keeps
    /// `1`, `1.0` and `true` apart, and a date or data apart from a string, as they are in the
    /// app. A string or data value longer than the cut allows is cut, and carries `size`,
    /// `returned_bytes` and `"truncated": true`.
    static func typed(_ value: PlistValue, cut: inout ValueCut) -> JSONValue {
        var fields: [String: JSONValue] = ["type": .string(value.kind.rawValue)]
        switch value {
        case .string(let string):
            fields.merge(cut.bytes(Data(string.utf8), asText: true)) { $1 }
        case .data(let data):
            fields.merge(cut.bytes(data, asText: false)) { $1 }
        case .integer(let number):
            fields["value"] = .integer(number)
        case .double(let number) where number.isFinite:
            fields["value"] = .double(number)
        case .double(let number):
            // NaN and ±infinity have no JSON number; the wire protocol's spellings, which
            // `defaults_set` reads back.
            fields["value"] = .string(number.isNaN ? "NaN" : number > 0 ? "+Infinity" : "-Infinity")
        case .bool(let flag):
            fields["value"] = .bool(flag)
        case .date(let date):
            fields["value"] = .init(date)
        case .array(let values):
            var members: [JSONValue] = []
            for member in values {
                members.append(typed(member, cut: &cut))
            }
            fields["value"] = .array(members)
        case .dictionary(let values):
            var members: [String: JSONValue] = [:]
            for (key, member) in values.sorted(by: { $0.key < $1.key }) {
                members[key] = typed(member, cut: &cut)
            }
            fields["value"] = .object(members)
        }
        return .object(fields)
    }

    /// How much of the string and data values in one answer is returned: each at most
    /// `valueLimit` bytes, and all of them together at most ``answerBudget``.
    struct ValueCut {
        let valueLimit: Int
        private var budget = DefaultsTools.answerBudget
        /// Whether a value was cut since ``takeIsCut()`` last asked.
        private var isCut = false

        init(valueLimit: Int) {
            self.valueLimit = valueLimit
        }

        /// The `value` field for these bytes (text or base64), with the cut spelled out when
        /// there is one.
        mutating func bytes(_ data: Data, asText: Bool) -> [String: JSONValue] {
            let limit = min(valueLimit, budget)
            guard data.count > limit else {
                budget -= data.count
                return ["value": .string(asText ? String(decoding: data, as: UTF8.self) : data.base64EncodedString())]
            }
            var fields = Output.bytes(data, limit: limit, forceBase64: !asText)
            if case .integer(let returned)? = fields["returned_bytes"] { budget -= returned }
            isCut = true
            fields["value"] = fields.removeValue(forKey: "content")
            fields["encoding"] = nil
            return fields
        }

        /// Whether a value was cut since the last call, for an entry's `value_truncated`.
        mutating func takeIsCut() -> Bool {
            defer { isCut = false }
            return isCut
        }
    }

    /// Reads `{"type": …, "value": …}` into the value the app will store; the members of an
    /// array or dictionary are typed values too. `name` says where in the argument it is.
    /// A double as JSON writes it: a number, or one of the strings the wire protocol uses for
    /// the values JSON numbers can't hold.
    private static func double(_ raw: JSONValue) -> Double? {
        switch raw {
        case .integer(let number): Double(number)
        case .double(let number): number
        case .string("NaN"): .nan
        case .string("+Infinity"), .string("Infinity"): .infinity
        case .string("-Infinity"): -.infinity
        default: nil
        }
    }

    static func plistValue(from argument: JSONValue?, name: String = "`value`") throws -> PlistValue {
        guard case .object(let fields)? = argument, case .string(let typeName)? = fields["type"], let raw = fields["value"] else {
            throw ToolError("\(name) must be an object with a `type` and a `value`, e.g. {\"type\": \"bool\", \"value\": true}.")
        }
        guard fields["truncated"] != .bool(true) else {
            throw ToolError(
                "\(name) is a value defaults_get cut short (\"truncated\": true); writing it back would store the cut. "
                    + "Read the key again with a larger max_value_bytes."
            )
        }
        guard let kind = PlistValue.Kind(rawValue: typeName) else {
            let kinds = PlistValue.Kind.allCases.map(\.rawValue).joined(separator: ", ")
            throw ToolError("Unknown value type \"\(typeName)\" in \(name); use one of \(kinds).")
        }
        switch (kind, raw) {
        case (.string, .string(let string)): return .string(string)
        case (.integer, .integer(let number)): return .integer(number)
        case (.double, _):
            if let number = double(raw) { return .double(number) }
        case (.bool, .bool(let flag)): return .bool(flag)
        case (.date, .string(let text)):
            guard let date = ToolArguments.isoDate(text) else {
                throw ToolError("A date value must be ISO 8601 text such as 2026-05-01T12:00:00Z.")
            }
            return .date(date)
        case (.data, .string(let base64)):
            guard let data = Data(base64Encoded: base64) else {
                throw ToolError("A data value must be base64 text.")
            }
            return .data(data)
        case (.array, .array(let members)):
            return .array(try members.enumerated().map { index, member in
                try plistValue(from: member, name: "item \(index) of \(name)")
            })
        case (.dictionary, .object(let members)):
            return .dictionary(try members.reduce(into: [:]) { values, member in
                values[member.key] = try plistValue(from: member.value, name: "member \"\(member.key)\" of \(name)")
            })
        default:
            break
        }
        throw ToolError("A \(kind.rawValue) value can't be \(raw.typeName): \(raw.jsonString()).")
    }
}

private extension PlistValue {
    /// One key's answer: `{"suite", "key", "value", "value_truncated"}`.
    func typedEntry(key: String, suite: String?, cut: inout DefaultsTools.ValueCut) -> JSONValue {
        let value = DefaultsTools.typed(self, cut: &cut)
        return ["suite": .init(suite), "key": .string(key), "value": value, "value_truncated": .bool(cut.takeIsCut())]
    }
}
