//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// A tool call's arguments, read with typed accessors that explain a wrong value precisely.
///
/// Each accessor returns `nil` for an absent argument (or an explicit `null`) and throws a
/// ``ToolError`` for one of the wrong type, so a tool reads like its schema: optional
/// arguments with `?? default`, required ones with `required…`.
public struct ToolArguments: Sendable {
    let values: [String: JSONValue]

    public init(_ values: [String: JSONValue] = [:]) {
        self.values = values
    }

    public func contains(_ name: String) -> Bool {
        values[name] != nil
    }

    /// The raw value, for arguments that accept several shapes.
    public func value(_ name: String) -> JSONValue? {
        if case .null? = values[name] { return nil }
        return values[name]
    }

    public func string(_ name: String) throws(ToolError) -> String? {
        switch value(name) {
        case nil: return nil
        case .string(let string): return string
        case let other?: throw mismatch(name, expected: "a string", got: other)
        }
    }

    public func requiredString(_ name: String) throws(ToolError) -> String {
        guard let string = try string(name) else { throw ToolError("Missing the required argument `\(name)`.") }
        return string
    }

    public func integer(_ name: String, in range: ClosedRange<Int>) throws(ToolError) -> Int? {
        let number: Int
        switch value(name) {
        case nil: return nil
        case .integer(let value): number = value
        case .double(let value) where value.rounded() == value && abs(value) < 1e15: number = Int(value)
        case let other?: throw mismatch(name, expected: "an integer", got: other)
        }
        guard range.contains(number) else {
            throw ToolError("`\(name)` must be between \(range.lowerBound) and \(range.upperBound); got \(number).")
        }
        return number
    }

    public func number(_ name: String, in range: ClosedRange<Double>) throws(ToolError) -> Double? {
        let number: Double
        switch value(name) {
        case nil: return nil
        case .integer(let value): number = Double(value)
        case .double(let value): number = value
        case let other?: throw mismatch(name, expected: "a number", got: other)
        }
        guard range.contains(number) else {
            throw ToolError("`\(name)` must be between \(range.lowerBound) and \(range.upperBound); got \(number).")
        }
        return number
    }

    public func bool(_ name: String) throws(ToolError) -> Bool? {
        switch value(name) {
        case nil: return nil
        case .bool(let value): return value
        case let other?: throw mismatch(name, expected: "true or false", got: other)
        }
    }

    public func requiredBool(_ name: String) throws(ToolError) -> Bool {
        guard let value = try bool(name) else { throw ToolError("Missing the required argument `\(name)`.") }
        return value
    }

    /// A string restricted to a fixed set of values (a JSON Schema `enum`).
    public func choice<Choice: RawRepresentable<String> & CaseIterable>(_ name: String, as type: Choice.Type) throws(ToolError) -> Choice? {
        guard let raw = try string(name) else { return nil }
        guard let choice = Choice(rawValue: raw) else {
            let allowed = Choice.allCases.map { "\"\($0.rawValue)\"" }.joined(separator: ", ")
            throw ToolError("`\(name)` must be one of \(allowed); got \"\(raw)\".")
        }
        return choice
    }

    public func uuid(_ name: String) throws(ToolError) -> UUID? {
        guard let raw = try string(name) else { return nil }
        guard let uuid = UUID(uuidString: raw) else {
            throw ToolError("`\(name)` must be an id as returned by another tool (a UUID); got \"\(raw)\".")
        }
        return uuid
    }

    public func requiredUUID(_ name: String) throws(ToolError) -> UUID {
        guard let uuid = try uuid(name) else { throw ToolError("Missing the required argument `\(name)`.") }
        return uuid
    }

    public func uuids(_ name: String) throws(ToolError) -> [UUID]? {
        switch value(name) {
        case nil: return nil
        case .array(let items):
            var ids: [UUID] = []
            for item in items {
                guard case .string(let raw) = item, let id = UUID(uuidString: raw) else {
                    throw ToolError("`\(name)` must be an array of ids (UUID strings); \(item.jsonString()) isn't one.")
                }
                ids.append(id)
            }
            return ids
        case let other?: throw mismatch(name, expected: "an array of ids", got: other)
        }
    }

    /// An ISO 8601 date-time, with or without fractional seconds.
    public func date(_ name: String) throws(ToolError) -> Date? {
        guard let raw = try string(name) else { return nil }
        guard let date = Self.isoDate(raw) else {
            throw ToolError("`\(name)` must be an ISO 8601 date-time such as 2026-05-01T12:00:00Z; got \"\(raw)\".")
        }
        return date
    }

    static func isoDate(_ text: String) -> Date? {
        let styles = [Date.ISO8601FormatStyle(includingFractionalSeconds: true), Date.ISO8601FormatStyle()]
        return styles.lazy.compactMap { try? $0.parse(text) }.first
    }

    private func mismatch(_ name: String, expected: String, got value: JSONValue) -> ToolError {
        ToolError("`\(name)` must be \(expected), not \(value.typeName).")
    }
}
