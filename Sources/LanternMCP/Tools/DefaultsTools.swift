//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// The app's key-value preferences: `UserDefaults` on Apple platforms, where a *suite* is a
/// named store (an App Group, say) and an omitted suite is `UserDefaults.standard`;
/// `SharedPreferences` and DataStore on Android, where a suite is a preferences file
/// (`datastore/<name>` for a DataStore) and an omitted suite is `<package>_preferences`.
enum DefaultsTools {
    static let all = [list, get, set, remove]

    /// Entries in one answer; preference stores are small, but an app can abuse them.
    static let entryLimit = 500

    private static let suite = Schema.string("Suite name from defaults_list. Omit for the app's standard defaults.")

    static let list = Tool(
        name: "defaults_list",
        title: "List defaults suites",
        description: """
            Lists the app's defaults suites: the standard one (no name) with its key count, and \
            named suites such as App Groups, Android preferences files and DataStores (datastore/<name>).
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
            "double" | "bool" | "date" | "data" | "array" | "dictionary" | "long" | "float" | "stringSet", \
            "value": …}; dates are ISO 8601, data is base64, arrays, dictionaries and string sets are \
            plain JSON. long, float and stringSet are Android's Long, Float and Set<String>.
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "suite": suite,
            "key": Schema.string("Exact key to read. Omit to read every key."),
            "prefix": Schema.string("Only keys starting with this text (case-sensitive). Ignored when key is given."),
        ]),
        annotations: .readOnly
    ) { call in
        let suiteName = try call.arguments.string("suite")
        let snapshot = try await call.session().fetchDefaults(suite: suiteName)
        if let key = try call.arguments.string("key") {
            guard let entry = snapshot.entries.first(where: { $0.key == key }) else {
                throw ToolError("The key \"\(key)\" isn't set in \(describe(suiteName)). defaults_get without a key lists every key.")
            }
            return ["suite": .init(suiteName), "key": .string(key), "value": typed(entry.value)]
        }
        let prefix = try call.arguments.string("prefix") ?? ""
        let entries = snapshot.entries.filter { $0.key.hasPrefix(prefix) }
        return [
            "suite": .init(suiteName),
            "total_keys": .integer(entries.count),
            "truncated": .bool(entries.count > entryLimit),
            "entries": .array(entries.prefix(entryLimit).map { ["key": .string($0.key), "value": typed($0.value)] }),
        ]
    }

    static let set = Tool(
        name: "defaults_set",
        title: "Write a default",
        description: """
            Sets a key to a typed value in the running app, and returns it once the app confirms. \
            Overwrites any existing value. The app must be connected. Apple apps store string, integer, \
            double, bool, date, data, array and dictionary; Android apps string, integer (32-bit), long, \
            float, double, bool and stringSet, and refuse others with a reason.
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
                        + "data; JSON for an array or dictionary (its members become strings, integers, doubles and booleans); "
                        + "an array of strings for a stringSet."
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
        return ["suite": .init(suiteName), "key": .string(key), "value": typed(stored)]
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

    /// `{"type": …, "value": …}`: the type keeps `1`, `1.0` and `true` apart, as they are in the app.
    static func typed(_ value: PlistValue) -> JSONValue {
        ["type": .string(value.kind.rawValue), "value": json(value)]
    }

    /// The value as plain JSON: dates as ISO 8601, data as base64.
    static func json(_ value: PlistValue) -> JSONValue {
        switch value {
        case .string(let string): .string(string)
        case .integer(let number): .integer(number)
        case .double(let number) where number.isFinite: .double(number)
        case .double(let number): .string(String(number)) // NaN and ±infinity have no JSON form.
        case .bool(let flag): .bool(flag)
        case .date(let date): .init(date)
        case .data(let data): .string(data.base64EncodedString())
        case .array(let values): .array(values.map(json))
        case .dictionary(let values): .object(values.mapValues(json))
        case .long(let number): .integer(Int(number))
        case .float(let number) where number.isFinite: .double(Double(number))
        case .float(let number): .string(String(number)) // NaN and ±infinity, as for a double.
        case .stringSet(let strings): .array(strings.map(JSONValue.string))
        }
    }

    /// Reads `{"type": …, "value": …}` into the value the app will store.
    static func plistValue(from argument: JSONValue?) throws -> PlistValue {
        guard case .object(let fields)? = argument, case .string(let typeName)? = fields["type"], let raw = fields["value"] else {
            throw ToolError("`value` must be an object with a `type` and a `value`, e.g. {\"type\": \"bool\", \"value\": true}.")
        }
        guard let kind = PlistValue.Kind(rawValue: typeName) else {
            let kinds = PlistValue.Kind.allCases.map(\.rawValue).joined(separator: ", ")
            throw ToolError("Unknown value type \"\(typeName)\"; use one of \(kinds).")
        }
        guard let value = try value(of: kind, from: raw) else {
            throw ToolError("A \(kind.rawValue) value can't be \(raw.typeName): \(raw.jsonString()).")
        }
        return value
    }

    /// `raw` read as a value of `kind`; `nil` when its JSON type can't hold one.
    private static func value(of kind: PlistValue.Kind, from raw: JSONValue) throws -> PlistValue? {
        switch (kind, raw) {
        case (.string, .string(let string)): .string(string)
        case (.integer, .integer(let number)): .integer(number)
        case (.double, .integer(let number)): .double(Double(number))
        case (.double, .double(let number)): .double(number)
        case (.bool, .bool(let flag)): .bool(flag)
        case (.long, .integer(let number)): .long(Int64(number))
        case (.float, .integer(let number)): .float(Float(number))
        case (.float, .double(let number)): .float(Float(number))
        case (.stringSet, .array(let members)): .stringSet(try members.map(setMember))
        case (.date, .string(let text)): .date(try date(from: text))
        case (.data, .string(let base64)): .data(try data(from: base64))
        case (.array, .array), (.dictionary, .object): try inferred(raw)
        default: nil
        }
    }

    private static func date(from text: String) throws -> Date {
        guard let date = ToolArguments.isoDate(text) else {
            throw ToolError("A date value must be ISO 8601 text such as 2026-05-01T12:00:00Z.")
        }
        return date
    }

    private static func data(from base64: String) throws -> Data {
        guard let data = Data(base64Encoded: base64) else {
            throw ToolError("A data value must be base64 text.")
        }
        return data
    }

    private static func setMember(_ member: JSONValue) throws -> String {
        guard case .string(let string) = member else {
            throw ToolError("A stringSet value must be an array of strings; it holds \(member.typeName) \(member.jsonString()).")
        }
        return string
    }

    /// Plain JSON inside an array or dictionary, typed by its JSON type.
    private static func inferred(_ value: JSONValue) throws -> PlistValue {
        switch value {
        case .string(let string): return .string(string)
        case .integer(let number): return .integer(number)
        case .double(let number): return .double(number)
        case .bool(let flag): return .bool(flag)
        case .array(let values): return .array(try values.map(inferred))
        case .object(let fields): return .dictionary(try fields.mapValues(inferred))
        case .null: throw ToolError("Defaults can't store null; leave the member out instead.")
        }
    }
}
