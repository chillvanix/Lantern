//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

// Host-side questions about recorded data. They live next to the types they ask about so
// that every host surface that filters (the Mac app's lists, its MCP tools) answers
// "which of these match?" with the same code.

/// Which recorded requests to show. Every condition left `nil` matches everything.
public struct TransactionQuery: Sendable, Hashable {
    public enum Outcome: Sendable, Hashable {
        /// Failed in transport, or answered with a 4xx/5xx status.
        case failed
        /// Still waiting for a response.
        case pending
    }

    /// Exact HTTP method, case-insensitive.
    public var method: String?
    /// Substring of the URL or of the GraphQL operation name, case-insensitive.
    public var text: String?
    /// Substring of the host, case-insensitive.
    public var host: String?
    /// Only requests with a status code in this range (pending and failed ones have none).
    public var statusCodes: ClosedRange<Int>?
    public var outcome: Outcome?
    /// Only requests started at or after this moment.
    public var since: Date?

    public init(
        method: String? = nil, text: String? = nil, host: String? = nil, statusCodes: ClosedRange<Int>? = nil,
        outcome: Outcome? = nil, since: Date? = nil
    ) {
        self.method = method
        self.text = text
        self.host = host
        self.statusCodes = statusCodes
        self.outcome = outcome
        self.since = since
    }

    public func matches(_ transaction: HTTPTransaction) -> Bool {
        if let method, transaction.method.caseInsensitiveCompare(method) != .orderedSame { return false }
        if let since, transaction.startDate < since { return false }
        if let statusCodes {
            guard let status = transaction.statusCode, statusCodes.contains(status) else { return false }
        }
        switch outcome {
        case .failed?: if !transaction.isFailure { return false }
        case .pending?: if transaction.state != .pending { return false }
        case nil: break
        }
        if let host, !host.isEmpty, !transaction.host.localizedCaseInsensitiveContains(host) { return false }
        if let text, !text.isEmpty {
            // The GraphQL operation is parsed from the body, so it's checked last and only when needed.
            let inURL = transaction.url.localizedCaseInsensitiveContains(text)
            if !inURL, transaction.graphQLOperation?.localizedCaseInsensitiveContains(text) != true { return false }
        }
        return true
    }
}

/// Which log entries to show. Every condition left `nil` matches everything.
public struct LogQuery: Sendable, Hashable {
    /// Levels to include; a minimum level is `LogQuery.levels(atLeast:)`.
    public var levels: Set<LogLevel>?
    public var source: LogSource?
    /// Exact category.
    public var category: String?
    /// Substring of the message or the category, case-insensitive.
    public var text: String?
    /// Only entries logged at or after this moment.
    public var since: Date?

    public init(
        levels: Set<LogLevel>? = nil, source: LogSource? = nil, category: String? = nil, text: String? = nil, since: Date? = nil
    ) {
        self.levels = levels
        self.source = source
        self.category = category
        self.text = text
        self.since = since
    }

    /// `minimum` and every more severe level.
    public static func levels(atLeast minimum: LogLevel) -> Set<LogLevel> {
        Set(LogLevel.allCases.filter { $0 >= minimum })
    }

    public func matches(_ entry: LogEntry) -> Bool {
        if let levels, !levels.contains(entry.level) { return false }
        if let source, entry.origin.source != source { return false }
        if let category, entry.category != category { return false }
        if let since, entry.date < since { return false }
        if let text, !text.isEmpty,
           !entry.message.localizedCaseInsensitiveContains(text), !entry.category.localizedCaseInsensitiveContains(text) {
            return false
        }
        return true
    }
}

/// Who wrote a log line, in terms that mean the same on every platform. Filters offer these
/// three rather than the raw origins, so that "the app's own logging" finds Lantern.log on
/// iOS and both Lantern.log and Timber on Android.
public enum LogSource: Sendable, Hashable, CaseIterable {
    /// The app's own calls through Lantern: `Lantern.log`, and on Android the `LanternTree`
    /// Timber tree.
    case app
    /// The platform's log: os_log / `os.Logger` / `NSLog` on Apple, Logcat on Android.
    case system
    /// stdout and stderr: `print`, `System.out`, `System.err`.
    case output
}

public extension LogEntry.Origin {
    var source: LogSource {
        switch self {
        case .lantern, .timber: .app
        case .osLog, .logcat: .system
        case .standardOutput: .output
        }
    }
}

// MARK: - Transaction conveniences

public extension HTTPTransaction {
    /// The URL's host, or the whole URL when it has none.
    var host: String { URLComponents(string: url)?.host ?? url }

    /// Failed in transport, or answered with a 4xx/5xx status.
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

    /// The request as a shell command that repeats it. Single-quoted throughout, so nothing
    /// in a header or body is interpreted by the shell. Binary bodies are left out.
    var curlCommand: String {
        var parts = ["curl"]
        if method != "GET" { parts.append("-X \(Self.shellQuoted(method))") }
        parts.append(Self.shellQuoted(url))
        for header in requestHeaders {
            parts.append("-H \(Self.shellQuoted("\(header.name): \(header.value)"))")
        }
        if let body = requestBody, let text = String(data: body.data, encoding: .utf8) {
            parts.append("--data-raw \(Self.shellQuoted(text))")
        }
        return parts.joined(separator: " \\\n  ")
    }

    private static func shellQuoted(_ string: String) -> String {
        "'" + string.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
