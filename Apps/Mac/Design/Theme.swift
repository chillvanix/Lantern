//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternKit
import SwiftUI

extension Color {
    /// The brand amber: warm, readable on both appearances.
    static let lantern = Color("AccentColor")
    static let cardBackground = Color(nsColor: .controlBackgroundColor)
    static let codeBackground = Color(nsColor: .textBackgroundColor)
    static let hairline = Color(nsColor: .separatorColor)
    /// Subtle fill for code and path wells inside cards; visible in both appearances.
    static let well = Color.primary.opacity(0.06)
}

extension LogLevel {
    var color: Color {
        switch self {
        case .debug: .secondary
        case .info: .blue
        case .notice: .teal
        case .warning: .orange
        case .error: .red
        case .fault: .pink
        }
    }

    var symbol: String {
        switch self {
        case .debug: "ladybug"
        case .info: "info.circle"
        case .notice: "bell"
        case .warning: "exclamationmark.triangle"
        case .error: "xmark.octagon"
        case .fault: "bolt.trianglebadge.exclamationmark"
        }
    }
}

extension PlistValue.Kind {
    var color: Color {
        switch self {
        case .string: .orange
        case .integer, .double, .long, .float: .blue
        case .bool: .purple
        case .date: .green
        case .data: .gray
        case .array, .stringSet: .teal
        case .dictionary: .indigo
        }
    }
}

enum HTTPStyle {
    static func color(forMethod method: String) -> Color {
        switch method.uppercased() {
        case "GET": .blue
        case "POST": .green
        case "PUT": .orange
        case "PATCH": .teal
        case "DELETE": .red
        default: .gray
        }
    }
}

/// Stable, pleasant colour per string (categories, app monograms).
enum Palette {
    // No reds or pinks: those mean "error" everywhere else in the app.
    private static let colors: [Color] = [.blue, .purple, .orange, .teal, .indigo, .green, .mint, .cyan, .brown]

    static func color(for string: String) -> Color {
        // FNV-1a: deterministic across launches, unlike `hashValue`.
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in string.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100_0000_01b3
        }
        return colors[Int(hash % UInt64(colors.count))]
    }
}

enum Format {
    static func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    static func duration(_ interval: TimeInterval) -> String {
        interval < 1 ? "\(Int((interval * 1000).rounded())) ms" : String(format: "%.2f s", interval)
    }

    /// "36 B", "1.2 KB" — fits narrow columns.
    static func compactBytes(_ count: Int) -> String {
        count < 1024 ? "\(count) B" : bytes(count)
    }

    /// Hours, minutes, seconds — for tables; `clock` adds milliseconds for consoles.
    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits))
    }

    static func clock(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).second(.twoDigits)
            .secondFraction(.fractional(3)))
    }

    static func uptime(since date: Date, now: Date = .now) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        let (hours, minutes, secs) = (seconds / 3600, seconds % 3600 / 60, seconds % 60)
        return hours > 0 ? "\(hours)h \(minutes)m" : minutes > 0 ? "\(minutes)m \(secs)s" : "\(secs)s"
    }

    static func hexDump(_ data: Data, limit: Int = 4096) -> String {
        let bytes = [UInt8](data.prefix(limit))
        var lines: [String] = []
        for offset in stride(from: 0, to: bytes.count, by: 16) {
            let row = bytes[offset..<min(offset + 16, bytes.count)]
            let hex = row.map { String(format: "%02x", $0) }.joined(separator: " ")
            let ascii = String(row.map { (0x20...0x7e).contains($0) ? Character(UnicodeScalar($0)) : "." })
            lines.append(String(format: "%08x  ", offset) + hex.padding(toLength: 48, withPad: " ", startingAt: 0) + "  " + ascii)
        }
        if data.count > limit { lines.append("… \(Format.bytes(data.count - limit)) more") }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Model conveniences

extension HTTPTransaction {
    var components: URLComponents? { URLComponents(string: url) }
    var host: String { components?.host ?? url }
    var pathAndQuery: String {
        guard let components else { return "" }
        let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        return components.percentEncodedQuery.map { "\(path)?\($0)" } ?? path
    }

    var isFailure: Bool { state == .failed || (statusCode ?? 0) >= 400 }

    /// "GetMenu" for GraphQL requests — every one of them hits the same `/graphql` URL,
    /// so the operation is what tells rows apart. Read from `operationName`, or from the
    /// first `query|mutation|subscription Name` in the document.
    var graphQLOperation: String? {
        guard let data = requestBody?.data,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let query = json["query"] as? String else { return nil }
        if let name = json["operationName"] as? String, !name.isEmpty { return name }
        let pattern = #"\b(query|mutation|subscription)\s+([A-Za-z_][A-Za-z0-9_]*)"#
        guard let match = query.range(of: pattern, options: .regularExpression) else { return nil }
        return query[match].split(whereSeparator: \.isWhitespace).last.map(String.init)
    }
    var responseSize: Int { responseBody?.totalSize ?? 0 }

    var statusColor: Color {
        if state == .failed { return .red }
        guard let statusCode else { return .secondary }
        switch statusCode {
        case 200..<300: return .green
        case 300..<400: return .blue
        case 400..<500: return .orange
        default: return .red
        }
    }

    var statusText: String {
        if state == .failed { return "Failed" }
        guard let statusCode else { return "Pending" }
        return "\(statusCode) \(HTTPURLResponse.localizedString(forStatusCode: statusCode).capitalized)"
    }

    // Non-optional sort keys for `Table`.
    var sortStatus: Int { state == .failed ? 1_000 : statusCode ?? -1 }
    var sortDuration: TimeInterval { duration ?? .infinity }

    var curlCommand: String {
        var parts = ["curl"]
        if method != "GET" { parts.append("-X \(shellQuoted(method))") }
        parts.append(shellQuoted(url))
        for header in requestHeaders {
            parts.append("-H \(shellQuoted("\(header.name): \(header.value)"))")
        }
        if let body = requestBody, let text = String(data: body.data, encoding: .utf8) {
            parts.append("--data-raw \(shellQuoted(text))")
        }
        return parts.joined(separator: " \\\n  ")
    }

    private func shellQuoted(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

extension DefaultsEntry {
    var kindTitle: String { value.kind.title }
}

extension PlistValue {
    /// One line for tables: readable dates, compact JSON for containers.
    var displayText: String {
        switch self {
        case .date(let date): date.formatted(date: .abbreviated, time: .standard)
        case .array, .dictionary, .stringSet:
            // JSONSerialization raises an Objective-C exception (which `try?` can't catch)
            // on anything it can't encode, so check first.
            JSONSerialization.isValidJSONObject(jsonObject)
                ? (try? JSONSerialization.data(withJSONObject: jsonObject, options: [.sortedKeys, .withoutEscapingSlashes]))
                    .map { String(decoding: $0, as: UTF8.self) } ?? summary
                : summary
        default: summary
        }
    }
}

extension FileItem {
    var sortModified: Date { modified ?? .distantPast }
    var fileExtension: String { (name as NSString).pathExtension.lowercased() }

    /// A storage root besides the sandbox, listed at its top: an App Group container
    /// (`@group.com.app`), or an Android app's external storage (`@external`, …).
    var isExtraRoot: Bool { path.hasPrefix("@") && !path.contains("/") }

    var displayName: String { isExtraRoot ? String(name.dropFirst()) : name }

    var kind: String {
        // Apple requires App Group identifiers to start with "group.".
        if isExtraRoot { return path.hasPrefix("@group.") ? "App Group" : "Storage" }
        if isSymbolicLink == true { return "Alias" }
        if isDirectory { return "Folder" }
        switch fileExtension {
        case "json": return "JSON"
        case "plist": return "Property List"
        case "xml": return "XML"
        case "png", "jpg", "jpeg", "heic", "gif", "webp": return "Image"
        case "sqlite", "sqlite3", "db", "store": return "Database"
        case "txt", "log", "md": return "Text"
        case "": return "File"
        default: return fileExtension.uppercased()
        }
    }

    var symbol: String {
        if isExtraRoot { return "square.stack.3d.up.fill" }
        if isSymbolicLink == true { return "arrow.up.right.square" }
        if isDirectory { return "folder.fill" }
        switch kind {
        case "JSON": return "curlybraces"
        case "Property List", "XML": return "list.bullet.rectangle"
        case "Image": return "photo"
        case "Database": return "cylinder.split.1x2"
        case "Text": return "doc.text"
        default: return name.contains("sqlite-") ? "cylinder" : "doc"
        }
    }

    var tint: Color {
        if isExtraRoot { return .teal }
        if isDirectory { return .lantern }
        switch kind {
        case "JSON": return .purple
        case "Property List": return .gray
        case "Image": return .pink
        case "Database": return .teal
        default: return .secondary
        }
    }
}

extension PlistValue {
    /// JSON-compatible Foundation object (dates as ISO 8601, data as base64).
    var jsonObject: Any {
        switch self {
        case .string(let value): value
        case .integer(let value): value
        case .double(let value): Self.jsonNumber(value)
        case .bool(let value): value
        case .date(let value): value.formatted(.iso8601)
        case .data(let value): value.base64EncodedString()
        case .array(let values): values.map(\.jsonObject)
        case .dictionary(let values): values.mapValues(\.jsonObject)
        case .long(let value): value
        // Through its shortest decimal text, so 0.1f shows as 0.1 and not 0.10000000149011612.
        case .float(let value): Self.jsonNumber(Double(value.description) ?? Double(value))
        case .stringSet(let values): values.sorted()
        }
    }

    /// Doubles as JSON: through Decimal where that's exact enough (so 4.2 prints as 4.2, not
    /// 4.2000000000000002), plain NSNumber for extreme magnitudes Decimal can't hold, and a
    /// string for NaN/±Infinity, which JSON has no syntax for.
    static func jsonNumber(_ value: Double) -> Any {
        guard value.isFinite else { return value.isNaN ? "NaN" : (value > 0 ? "+Infinity" : "-Infinity") }
        let magnitude = abs(value)
        if magnitude == 0 || (1e-100...1e100).contains(magnitude), let decimal = Decimal(string: String(value)) {
            return NSDecimalNumber(decimal: decimal)
        }
        return NSNumber(value: value)
    }

    var prettyJSON: String {
        let object = jsonObject
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return summary }
        return String(decoding: data, as: UTF8.self)
    }

    var copyText: String { isContainer ? prettyJSON : summary }
}

enum Pasteboard {
    static func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}
