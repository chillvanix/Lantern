//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// A property-list value: everything `UserDefaults` can store, in a form that is
/// `Codable`, `Sendable` and keeps the distinction between `Bool`, `Int` and `Double`
/// that `NSNumber` erases.
public indirect enum PlistValue: Hashable, Sendable {
    case string(String)
    case integer(Int)
    case double(Double)
    case bool(Bool)
    case date(Date)
    case data(Data)
    case array([PlistValue])
    case dictionary([String: PlistValue])

    public enum Kind: String, CaseIterable, Codable, Sendable {
        case string, integer, double, bool, date, data, array, dictionary

        public var title: String {
            switch self {
            case .string: "String"
            case .integer: "Int"
            case .double: "Double"
            case .bool: "Boolean"
            case .date: "Date"
            case .data: "Data"
            case .array: "Array"
            case .dictionary: "Dictionary"
            }
        }
    }

    public var kind: Kind {
        switch self {
        case .string: .string
        case .integer: .integer
        case .double: .double
        case .bool: .bool
        case .date: .date
        case .data: .data
        case .array: .array
        case .dictionary: .dictionary
        }
    }

    public var isContainer: Bool { kind == .array || kind == .dictionary }

    /// One-line human-readable rendering, used in tables.
    public var summary: String {
        switch self {
        case .string(let value): value
        case .integer(let value): String(value)
        case .double(let value): value.formatted(.number.precision(.fractionLength(0...6)))
        case .bool(let value): value ? "true" : "false"
        case .date(let value): value.formatted(.iso8601)
        case .data(let value): ByteCountFormatter.string(fromByteCount: Int64(value.count), countStyle: .file)
        case .array(let values): values.count == 1 ? "1 item" : "\(values.count) items"
        case .dictionary(let values): values.count == 1 ? "1 key" : "\(values.count) keys"
        }
    }

    /// Children for outline rendering, sorted for dictionaries.
    public var children: [(key: String, value: PlistValue)] {
        switch self {
        case .array(let values): values.enumerated().map { ("[\($0.offset)]", $0.element) }
        case .dictionary(let values): values.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        default: []
        }
    }
}

// MARK: - Comparing across the wire

extension PlistValue {
    /// Whether two values are the same as far as the wire can tell, which `==` is too strict
    /// for once a value has been to the app and back:
    ///
    /// - Dates travel as milliseconds since 1970 in a `Double` (``WireCoding``), and the
    ///   conversions on the way rarely return the same `Date` bit for bit:
    ///   `2026-05-01T12:00:00.123Z` comes back about 100 ns later. Dates are equivalent when
    ///   they are less than a millisecond apart, the wire's resolution. A tolerance rather
    ///   than rounding both: ISO 8601 output cuts `.1239` to `.123`, and rounding would put
    ///   the two in different milliseconds.
    /// - NaN, which a `Double` default can hold, is not equal to itself.
    ///
    /// Containers compare element by element under the same rules.
    public func isEquivalent(to other: PlistValue) -> Bool {
        switch (self, other) {
        case let (.date(lhs), .date(rhs)):
            return lhs == rhs || abs(lhs.timeIntervalSince(rhs)) < 0.001
        case let (.double(lhs), .double(rhs)):
            return lhs == rhs || (lhs.isNaN && rhs.isNaN)
        case let (.array(lhs), .array(rhs)):
            return lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { $0.isEquivalent(to: $1) }
        case let (.dictionary(lhs), .dictionary(rhs)):
            return lhs.count == rhs.count && lhs.allSatisfy { key, value in
                rhs[key].map(value.isEquivalent) ?? false
            }
        default:
            return self == other
        }
    }
}

extension DefaultsSnapshot {
    /// Whether the snapshot holds `key` with a value equivalent to `value` (see
    /// ``PlistValue/isEquivalent(to:)``), e.g. to confirm a write reached the app.
    public func contains(_ key: String, equivalentTo value: PlistValue) -> Bool {
        entries.contains { $0.key == key && $0.value.isEquivalent(to: value) }
    }
}

// MARK: - Codable

extension PlistValue: Codable {
    private enum CodingKeys: String, CodingKey { case type, value }

    /// How deep values may nest. Encoding and decoding call themselves for every level, and a
    /// value nested a few hundred deep would overflow the stack of the inspected app's thread.
    static let maximumDepth = 64

    public init(from decoder: Decoder) throws {
        // Each level adds two keys to the path: "value", and the index or key in the container.
        guard decoder.codingPath.count <= Self.maximumDepth * 2 + 16 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Values are nested too deep."))
        }
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Kind.self, forKey: .type) {
        case .string: self = .string(try container.decode(String.self, forKey: .value))
        case .integer: self = .integer(try container.decode(Int.self, forKey: .value))
        case .double: self = .double(try container.decode(Double.self, forKey: .value))
        case .bool: self = .bool(try container.decode(Bool.self, forKey: .value))
        case .date: self = .date(try container.decode(Date.self, forKey: .value))
        case .data: self = .data(try container.decode(Data.self, forKey: .value))
        case .array: self = .array(try container.decode([PlistValue].self, forKey: .value))
        case .dictionary: self = .dictionary(try container.decode([String: PlistValue].self, forKey: .value))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .type)
        switch self {
        case .string(let value): try container.encode(value, forKey: .value)
        case .integer(let value): try container.encode(value, forKey: .value)
        case .double(let value): try container.encode(value, forKey: .value)
        case .bool(let value): try container.encode(value, forKey: .value)
        // As the encoder writes any date (milliseconds since 1970), but as a number of our own: its
        // rule for infinite numbers doesn't cover dates, and one "never expires" date
        // (`Date(timeIntervalSinceReferenceDate: .infinity)`) would fail the whole snapshot.
        case .date(let value): try container.encode(value.timeIntervalSince1970 * 1000, forKey: .value)
        case .data(let value): try container.encode(value, forKey: .value)
        case .array(let value): try container.encode(value, forKey: .value)
        case .dictionary(let value): try container.encode(value, forKey: .value)
        }
    }
}

// MARK: - Foundation bridging

extension PlistValue {
    /// Converts a value read from `UserDefaults` / `PropertyListSerialization`.
    /// Returns `nil` for anything that is not a property-list type. A container nested deeper than
    /// ``maximumDepth`` is replaced by a text that says so.
    public init?(foundation value: Any) {
        self.init(foundation: value, depth: 0)
    }

    private init?(foundation value: Any, depth: Int) {
        switch value {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            self = .bool(number.boolValue)
        case let number as NSNumber where CFNumberIsFloatType(number):
            self = .double(number.doubleValue)
        case let number as NSNumber:
            // An unsigned value over `Int.max` would come out negative; as a `Double` it's close.
            self = Int(exactly: number).map(PlistValue.integer) ?? .double(number.doubleValue)
        case let string as String:
            self = .string(string)
        case let date as Date:
            self = .date(date)
        case let data as Data:
            self = .data(data)
        case is [Any] where depth >= Self.maximumDepth, is [String: Any] where depth >= Self.maximumDepth:
            self = .string("(nested too deep to show)")
        case let array as [Any]:
            self = .array(array.compactMap { PlistValue(foundation: $0, depth: depth + 1) })
        case let dictionary as [String: Any]:
            self = .dictionary(dictionary.compactMapValues { PlistValue(foundation: $0, depth: depth + 1) })
        default:
            return nil
        }
    }

    /// The Foundation object to hand back to `UserDefaults.set(_:forKey:)`.
    public var foundationValue: Any {
        switch self {
        case .string(let value): value
        case .integer(let value): value
        case .double(let value): value
        case .bool(let value): value
        case .date(let value): value
        case .data(let value): value
        case .array(let values): values.map(\.foundationValue)
        case .dictionary(let values): values.mapValues(\.foundationValue)
        }
    }

    /// Parses user input typed into an editor for a value of the given kind.
    public static func parse(_ text: String, as kind: Kind) -> PlistValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch kind {
        case .string:
            return .string(text)
        case .integer:
            return Int(trimmed).map(PlistValue.integer)
        case .double:
            return Double(trimmed.replacingOccurrences(of: ",", with: ".")).map(PlistValue.double)
        case .bool:
            switch trimmed.lowercased() {
            case "true", "yes", "1": return .bool(true)
            case "false", "no", "0": return .bool(false)
            default: return nil
            }
        case .date:
            return (try? Date(trimmed, strategy: .iso8601)).map(PlistValue.date)
        case .data, .array, .dictionary:
            // Containers and blobs are edited as JSON / base64 by the caller.
            return nil
        }
    }
}
