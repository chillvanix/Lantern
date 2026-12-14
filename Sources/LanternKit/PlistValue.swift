//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// A property-list value: everything `UserDefaults` can store, in a form that is
/// `Codable`, `Sendable` and keeps the distinction between `Bool`, `Int` and `Double`
/// that `NSNumber` erases.
///
/// The name comes from iOS, where every stored value is a property list. Android's
/// preferences add three kinds of their own — `long`, `float` and `stringSet` — so that a
/// value read from `SharedPreferences` or DataStore goes back with exactly the type it
/// had: reading a `Long` key with `getInt` throws, and a `Float` written as a `Double`
/// would become a different DataStore key. Apple platforms never produce these three.
/// docs/protocol.md specifies the wire shape and the Android mapping.
public indirect enum PlistValue: Hashable, Sendable {
    case string(String)
    /// The platform's everyday integer: 64-bit on Apple platforms, Android's 32-bit `Int`.
    case integer(Int)
    case double(Double)
    case bool(Bool)
    case date(Date)
    case data(Data)
    case array([PlistValue])
    case dictionary([String: PlistValue])
    /// Android's 64-bit `Long` preference.
    case long(Int64)
    /// Android's 32-bit `Float` preference, the only decimal `SharedPreferences` stores.
    case float(Float)
    /// Android's `Set<String>` preference. A set has no order, so senders sort it.
    case stringSet([String])

    public enum Kind: String, CaseIterable, Codable, Sendable {
        case string, integer, double, bool, date, data, array, dictionary, long, float, stringSet

        public var title: String {
            switch self {
            case .string: "String"
            case .integer: "Number"
            case .double: "Decimal"
            case .bool: "Boolean"
            case .date: "Date"
            case .data: "Data"
            case .array: "Array"
            case .dictionary: "Dictionary"
            case .long: "Long"
            case .float: "Float"
            case .stringSet: "String Set"
            }
        }

        /// The kinds a host offers for a new value in `suite`, in menu order. An Android
        /// app's preferences can't store dates, a `SharedPreferences` file can't store a
        /// `Double` (only DataStore can), and an Apple app's defaults have no `Long`, `Float`
        /// or string set; offering those would only produce a failed write.
        public static func creatable(on platform: Platform?, suite: String?) -> [Kind] {
            guard platform == .android else { return [.string, .integer, .double, .bool, .date] }
            return isDataStore(suite)
                ? [.string, .integer, .long, .float, .double, .bool, .stringSet]
                : [.string, .integer, .long, .float, .bool, .stringSet]
        }

        /// Android's DataStore files appear as suites named `datastore/<name>`
        /// (docs/protocol.md, Android preferences); every other suite is `SharedPreferences`.
        private static func isDataStore(_ suite: String?) -> Bool {
            suite?.hasPrefix("datastore/") ?? false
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
        case .long: .long
        case .float: .float
        case .stringSet: .stringSet
        }
    }

    /// Whether the value is shown as a collection of children rather than edited as text.
    public var isContainer: Bool {
        switch kind {
        case .array, .dictionary, .stringSet: true
        default: false
        }
    }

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
        case .long(let value): String(value)
        case .float(let value): value.formatted(.number.precision(.fractionLength(0...6)))
        case .stringSet(let values): values.count == 1 ? "1 string" : "\(values.count) strings"
        }
    }

    /// Children for outline rendering, sorted for dictionaries and sets.
    public var children: [(key: String, value: PlistValue)] {
        switch self {
        case .array(let values): values.enumerated().map { ("[\($0.offset)]", $0.element) }
        case .dictionary(let values): values.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        case .stringSet(let values): values.sorted().enumerated().map { ("[\($0.offset)]", .string($0.element)) }
        default: []
        }
    }
}

// MARK: - Codable

extension PlistValue: Codable {
    private enum CodingKeys: String, CodingKey { case type, value }

    public init(from decoder: Decoder) throws {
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
        case .long: self = .long(try container.decode(Int64.self, forKey: .value))
        case .float: self = .float(try container.decode(Float.self, forKey: .value))
        case .stringSet: self = .stringSet(try container.decode([String].self, forKey: .value))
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
        case .date(let value): try container.encode(value, forKey: .value)
        case .data(let value): try container.encode(value, forKey: .value)
        case .array(let value): try container.encode(value, forKey: .value)
        case .dictionary(let value): try container.encode(value, forKey: .value)
        case .long(let value): try container.encode(value, forKey: .value)
        case .float(let value): try container.encode(value, forKey: .value)
        case .stringSet(let value): try container.encode(value, forKey: .value)
        }
    }
}

// MARK: - Foundation bridging

extension PlistValue {
    /// Converts a value read from `UserDefaults` / `PropertyListSerialization`.
    /// Returns `nil` for anything that is not a property-list type.
    public init?(foundation value: Any) {
        switch value {
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            self = .bool(number.boolValue)
        case let number as NSNumber where CFNumberIsFloatType(number):
            self = .double(number.doubleValue)
        case let number as NSNumber:
            self = .integer(number.intValue)
        case let string as String:
            self = .string(string)
        case let date as Date:
            self = .date(date)
        case let data as Data:
            self = .data(data)
        case let array as [Any]:
            self = .array(array.compactMap(PlistValue.init(foundation:)))
        case let dictionary as [String: Any]:
            self = .dictionary(dictionary.compactMapValues(PlistValue.init(foundation:)))
        default:
            return nil
        }
    }

    /// The Foundation object to hand back to `UserDefaults.set(_:forKey:)`. Android's own
    /// kinds become their nearest property-list type; hosts don't offer them to Apple apps.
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
        case .long(let value): value
        case .float(let value): value
        case .stringSet(let values): values
        }
    }

    /// What an editor says when `parse` rejects the input.
    public static func invalidInputMessage(for kind: Kind, on platform: Platform?) -> String {
        if kind == .integer, platform == .android {
            return "Not a valid Android Int (−2,147,483,648…2,147,483,647); use Long for larger numbers"
        }
        return "Not a valid \(kind.title.lowercased())"
    }

    /// Whether the one-string-per-line editor can show this set without losing anything:
    /// an empty string or one with a line break in it has no line of its own.
    public static func isEditableAsLines(_ strings: [String]) -> Bool {
        strings.allSatisfy { !$0.isEmpty && !$0.contains(where: \.isNewline) }
    }

    /// Parses user input typed into an editor for a value of the given kind, for an app on
    /// `platform`. On Android `integer` is Java's 32-bit `Int`, so a larger number is
    /// rejected here, where the user can still fix it, instead of coming back as a failure.
    public static func parse(_ text: String, as kind: Kind, on platform: Platform? = nil) -> PlistValue? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let decimal = trimmed.replacingOccurrences(of: ",", with: ".")
        switch kind {
        case .string:
            return .string(text)
        case .integer:
            guard let value = Int(trimmed) else { return nil }
            if platform == .android, Int32(exactly: value) == nil { return nil }
            return .integer(value)
        case .long:
            return Int64(trimmed).map(PlistValue.long)
        case .double:
            return Double(decimal).map(PlistValue.double)
        case .float:
            return Float(decimal).map(PlistValue.float)
        case .bool:
            switch trimmed.lowercased() {
            case "true", "yes", "1": return .bool(true)
            case "false", "no", "0": return .bool(false)
            default: return nil
            }
        case .date:
            return (try? Date(trimmed, strategy: .iso8601)).map(PlistValue.date)
        case .stringSet:
            // One string per line; a set can't hold the same one twice.
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            return .stringSet(Set(lines).sorted())
        case .data, .array, .dictionary:
            // Containers and blobs are edited as JSON / base64 by the caller.
            return nil
        }
    }
}
