//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternHost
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

/// A colour for text. On light backgrounds it's darker: orange, green or teal text reads at about
/// 2:1 on white, and at 3:1 or less on its own pale tint; this brings every colour used to 4.5:1.
struct ReadableColor: ShapeStyle {
    let color: Color

    func resolve(in environment: EnvironmentValues) -> Color {
        environment.colorScheme == .light ? color.mix(with: .black, by: 0.3) : color
    }
}

extension ShapeStyle where Self == ReadableColor {
    static func readable(_ color: Color) -> ReadableColor { ReadableColor(color: color) }
}

/// Code and data (URLs, log lines, JSON, SQL, keys) are set in JetBrains Mono, bundled under the
/// SIL Open Font License. It's the NL cut, without ligatures: an inspector shows text exactly as
/// the app sent it, so `->` and `!=` must not turn into arrows and signs.
extension Font {
    static func code(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        .custom(CodeFace.name(for: weight), size: CodeFace.fitted(CodeFace.size(for: style)), relativeTo: style)
    }

    static func code(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .custom(CodeFace.name(for: weight), size: CodeFace.fitted(size))
    }
}

extension NSFont {
    /// The AppKit twin of `Font.code`, for text views; SF Mono if the bundled face is missing.
    nonisolated static func code(size: CGFloat) -> NSFont {
        NSFont(name: CodeFace.name(for: .regular), size: CodeFace.fitted(size)) ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }
}

private nonisolated enum CodeFace {
    /// Bundled weights; lighter or heavier requests take the nearest.
    static func name(for weight: Font.Weight) -> String {
        switch weight {
        case .medium: "JetBrainsMonoNL-Medium"
        case .semibold: "JetBrainsMonoNL-SemiBold"
        case .bold, .heavy, .black: "JetBrainsMonoNL-Bold"
        default: "JetBrainsMonoNL-Regular"
        }
    }

    /// JetBrains Mono runs larger than SF at the same point size: half a point less lines it up
    /// with the text around it. Small sizes stay, where half a point costs legibility.
    static func fitted(_ size: CGFloat) -> CGFloat {
        size >= 12 ? size - 0.5 : size
    }

    /// The macOS text style sizes.
    static func size(for style: Font.TextStyle) -> CGFloat {
        switch style {
        case .largeTitle: 26
        case .title: 22
        case .title2: 17
        case .title3: 15
        case .headline, .body: 13
        case .callout: 12
        case .subheadline: 11
        case .footnote, .caption: 10
        case .caption2: 10
        @unknown default: 13
        }
    }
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
        case .integer, .double: .blue
        case .bool: .purple
        case .date: .green
        case .data: .gray
        case .array: .teal
        case .dictionary: .indigo
        }
    }
}

enum HTTPStyle {
    /// The standard reason phrase: Foundation's localized one says "No Error" for 200 and
    /// "Moved Temporarily" for 302, which is not what a server sends.
    static func reasonPhrase(for code: Int) -> String {
        let phrases = [
            100: "Continue", 101: "Switching Protocols",
            200: "OK", 201: "Created", 202: "Accepted", 204: "No Content", 206: "Partial Content",
            301: "Moved Permanently", 302: "Found", 303: "See Other", 304: "Not Modified",
            307: "Temporary Redirect", 308: "Permanent Redirect",
            400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
            405: "Method Not Allowed", 408: "Request Timeout", 409: "Conflict", 410: "Gone",
            413: "Content Too Large", 415: "Unsupported Media Type", 422: "Unprocessable Content",
            429: "Too Many Requests",
            500: "Internal Server Error", 501: "Not Implemented", 502: "Bad Gateway",
            503: "Service Unavailable", 504: "Gateway Timeout",
        ]
        return phrases[code] ?? HTTPURLResponse.localizedString(forStatusCode: code).capitalized
    }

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

nonisolated enum Format {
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

    /// Hours, minutes, seconds — for tables; `clock` adds milliseconds for consoles. 24-hour in
    /// every region: columns this narrow have no room for AM and PM, and 09:41 alone could be both.
    static func time(_ date: Date) -> String {
        date.formatted(Date.VerbatimFormatStyle(
            format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
            timeZone: .current, calendar: Calendar(identifier: .gregorian)
        ))
    }

    static func clock(_ date: Date) -> String {
        date.formatted(Date.VerbatimFormatStyle(
            format: """
                \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\
                \(second: .twoDigits).\(secondFraction: .fractional(3))
                """,
            timeZone: .current, calendar: Calendar(identifier: .gregorian)
        ))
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
    var pathAndQuery: String {
        guard let components else { return "" }
        let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        return components.percentEncodedQuery.map { "\(path)?\($0)" } ?? path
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
        return "\(statusCode) \(HTTPStyle.reasonPhrase(for: statusCode))"
    }

    // Non-optional sort keys for `Table`.
    var sortStatus: Int { state == .failed ? 1_000 : statusCode ?? -1 }
    var sortDuration: TimeInterval { duration ?? .infinity }
}

extension DefaultsEntry {
    var kindTitle: String { value.kind.title }
}

extension PlistValue {
    /// One line for tables: readable dates, compact JSON for containers.
    var displayText: String {
        switch self {
        case .date(let date): date.formatted(date: .abbreviated, time: .standard)
        // As Swift prints it: every digit the value has (1e-07, 0.123456789), and 0.75 rather than
        // the locale's 0,75. It's a value, not prose.
        case .double(let value): "\(value)"
        case .array, .dictionary:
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

    /// A top-level App Group container (`@group.com.app`).
    var isAppGroup: Bool { path.hasPrefix("@") && !path.contains("/") }

    var displayName: String { isAppGroup ? String(name.dropFirst()) : name }

    var kind: String {
        if isAppGroup { return "App Group" }
        if isSymbolicLink == true { return "Alias" }
        if isDirectory { return "Folder" }
        switch fileExtension {
        case "json": return "JSON"
        case "plist": return "Property List"
        case "png", "jpg", "jpeg", "heic", "gif", "webp": return "Image"
        case "sqlite", "sqlite3", "db", "store": return "Database"
        case "txt", "log", "md": return "Text"
        case "": return "File"
        default: return fileExtension.uppercased()
        }
    }

    var symbol: String {
        if isAppGroup { return "square.stack.3d.up.fill" }
        if isSymbolicLink == true { return "arrow.up.right.square" }
        if isDirectory { return "folder.fill" }
        switch kind {
        case "JSON": return "curlybraces"
        case "Property List": return "list.bullet.rectangle"
        case "Image": return "photo"
        case "Database": return "cylinder.split.1x2"
        case "Text": return "doc.text"
        default: return name.contains("sqlite-") ? "cylinder" : "doc"
        }
    }

    var tint: Color {
        if isAppGroup { return .teal }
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
