//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// Builders for the small part of JSON Schema that tool arguments need. Every description is
/// written for the model: what the value means and what it defaults to.
enum Schema {
    /// The arguments object. Unknown properties are refused, so a misspelt argument is an
    /// error the model sees instead of a filter that silently doesn't apply.
    static func object(_ properties: [String: JSONValue] = [:], required: [String] = []) -> JSONValue {
        [
            "type": "object",
            "properties": .object(properties),
            "required": .array(required.map(JSONValue.string)),
            "additionalProperties": false,
        ]
    }

    static func string(_ description: String, oneOf values: [String]? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "string", "description": .string(description)]
        if let values { schema["enum"] = .array(values.map(JSONValue.string)) }
        return .object(schema)
    }

    static func integer(_ description: String, minimum: Int? = nil, maximum: Int? = nil, default value: Int? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "integer", "description": .string(description)]
        if let minimum { schema["minimum"] = .integer(minimum) }
        if let maximum { schema["maximum"] = .integer(maximum) }
        if let value { schema["default"] = .integer(value) }
        return .object(schema)
    }

    static func number(_ description: String, minimum: Double? = nil, maximum: Double? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "number", "description": .string(description)]
        if let minimum { schema["minimum"] = .double(minimum) }
        if let maximum { schema["maximum"] = .double(maximum) }
        return .object(schema)
    }

    static func boolean(_ description: String, default value: Bool? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "boolean", "description": .string(description)]
        if let value { schema["default"] = .bool(value) }
        return .object(schema)
    }

    static func array(of items: JSONValue, _ description: String, minimumCount: Int? = nil) -> JSONValue {
        var schema: [String: JSONValue] = ["type": "array", "items": items, "description": .string(description)]
        if let minimumCount { schema["minItems"] = .integer(minimumCount) }
        return .object(schema)
    }

    /// A value of one of several JSON types (e.g. a push payload as an object or as text).
    static func anyOf(_ types: [String], _ description: String) -> JSONValue {
        ["type": .array(types.map(JSONValue.string)), "description": .string(description)]
    }

    // MARK: Shared arguments

    static let sessionID = string(
        "Session id from list_sessions. Optional when exactly one app is connected; that one is used."
    )

    static let since = string("Only items at or after this moment, as an ISO 8601 date-time (e.g. 2026-05-01T12:00:00Z).")

    static let header: JSONValue = object(
        ["name": string("Header name."), "value": string("Header value.")],
        required: ["name", "value"]
    )
}
