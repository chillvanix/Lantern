//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// A parsed JSON document, compared by meaning rather than by bytes: key order,
/// whitespace and escaping (`\/` vs `/`) don't matter; types and values do.
///
/// This is the equality the protocol fixtures promise to every implementation. Two
/// details are deliberate:
/// - `true` is not `1`. `JSONSerialization` hands both back as `NSNumber`, and comparing
///   those directly would let a boolean pass for a number.
/// - Integers are compared exactly, not through `Double`: `9007199254740993` (2⁵³ + 1)
///   has no `Double`, and a decoder that goes through one gets a different `Long` back.
///   An integer and a decimal are equal when they denote the same number (`3` and `3.0`),
///   since a JSON writer may print either.
enum JSONValue: Equatable, CustomStringConvertible {
    case null
    case bool(Bool)
    case integer(Int64)
    case decimal(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(parsing data: Data) throws {
        self = try JSONValue(foundation: JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]))
    }

    private init(foundation value: Any) throws {
        switch value {
        case is NSNull:
            self = .null
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            self = .bool(number.boolValue)
        case let number as NSNumber where CFNumberIsFloatType(number):
            self = .decimal(number.doubleValue)
        case let number as NSNumber:
            self = .integer(number.int64Value)
        case let string as String:
            self = .string(string)
        case let array as [Any]:
            self = .array(try array.map(JSONValue.init(foundation:)))
        case let object as [String: Any]:
            self = .object(try object.mapValues(JSONValue.init(foundation:)))
        default:
            throw CocoaError(.coderReadCorrupt)
        }
    }

    static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        lhs.firstDifference(from: rhs) == nil
    }

    /// Where two documents first disagree, as a path like `$.hello._0.plugins[2]`, or `nil`.
    func firstDifference(from other: JSONValue, at path: String = "$") -> String? {
        switch (self, other) {
        case (.null, .null):
            return nil
        case let (.bool(lhs), .bool(rhs)):
            return lhs == rhs ? nil : "\(path): \(lhs) ≠ \(rhs)"
        case let (.integer(lhs), .integer(rhs)):
            return lhs == rhs ? nil : "\(path): \(lhs) ≠ \(rhs)"
        case (.integer, .decimal), (.decimal, .integer), (.decimal, .decimal):
            return numericValue == other.numericValue ? nil : "\(path): \(self) ≠ \(other)"
        case let (.string(lhs), .string(rhs)):
            return lhs == rhs ? nil : "\(path): \(self) ≠ \(other)"
        case let (.array(lhs), .array(rhs)):
            guard lhs.count == rhs.count else { return "\(path): \(lhs.count) elements ≠ \(rhs.count)" }
            for (index, pair) in zip(lhs, rhs).enumerated() {
                if let difference = pair.0.firstDifference(from: pair.1, at: "\(path)[\(index)]") { return difference }
            }
            return nil
        case let (.object(lhs), .object(rhs)):
            let keys = Set(lhs.keys).symmetricDifference(rhs.keys)
            guard keys.isEmpty else { return "\(path): keys \(keys.sorted()) are only on one side" }
            for key in lhs.keys.sorted() {
                if let difference = lhs[key]!.firstDifference(from: rhs[key]!, at: "\(path).\(key)") { return difference }
            }
            return nil
        default:
            return "\(path): \(self) ≠ \(other)"
        }
    }

    private var numericValue: Double? {
        switch self {
        case .integer(let value): Double(value)
        case .decimal(let value): value
        default: nil
        }
    }

    var description: String {
        switch self {
        case .null: "null"
        case .bool(let value): String(value)
        case .integer(let value): String(value)
        case .decimal(let value): String(value)
        case .string(let value): "\"\(value)\""
        case .array(let values): "[\(values.count) elements]"
        case .object(let values): "{\(values.keys.sorted().joined(separator: ", "))}"
        }
    }
}
