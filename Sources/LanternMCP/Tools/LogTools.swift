//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// The app's console: its own Lantern log calls, the system log, and stdout/stderr.
enum LogTools {
    static let all = [query, clear]

    /// Longest message returned; a stray `print` of a whole response can be megabytes.
    static let messageLimit = 4_000

    static let query = Tool(
        name: "logs_query",
        title: "Query logs",
        description: """
            Log entries matching the filters: the most recent `limit` matches, oldest first. \
            Messages over 4000 characters are cut with a note saying how much was left out.
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "min_level": Schema.string("Only this level and more severe ones.", oneOf: Level.allCases.map(\.rawValue)),
            "category": Schema.string("Only this exact category (os.Logger category, Lantern.log category)."),
            "origin": Schema.string(
                "Only entries from one source: lantern (the SDK's log call, and its Timber tree on Android), "
                    + "system (os_log / NSLog on Apple, Logcat on Android), stdout (print, System.out, stdout and stderr).",
                oneOf: Origin.allCases.map(\.rawValue)
            ),
            "text": Schema.string("Only messages or categories containing this text, case-insensitive."),
            "since": Schema.since,
            "limit": Schema.integer("How many to return at most.", minimum: 1, maximum: 1_000, default: 100),
        ]),
        annotations: .readOnly
    ) { call in
        let arguments = call.arguments
        let query = LogQuery(
            levels: try arguments.choice("min_level", as: Level.self).map { LogQuery.levels(atLeast: $0.level) },
            source: try arguments.choice("origin", as: Origin.self)?.source,
            category: try arguments.string("category"),
            text: try arguments.string("text"),
            since: try arguments.date("since")
        )
        let matches = try call.session().logEntries.filter(query.matches)
        let limit = try arguments.integer("limit", in: 1...1_000) ?? 100
        return Output.tail(matches, limit: limit, key: "entries", entry)
    }

    static let clear = Tool(
        name: "logs_clear",
        title: "Clear logs",
        description: "Deletes every recorded log entry, in the app and in Lantern. The app must be connected.",
        inputSchema: Schema.object(["session_id": Schema.sessionID]),
        annotations: .destructive(idempotent: true)
    ) { call in
        try await call.session().clearLogHistory()
        return ["cleared": true]
    }

    // MARK: - Vocabulary

    /// Level names as tools spell them.
    enum Level: String, CaseIterable {
        case debug, info, notice, warning, error, fault

        init(_ level: LogLevel) {
            self = switch level {
            case .debug: .debug
            case .info: .info
            case .notice: .notice
            case .warning: .warning
            case .error: .error
            case .fault: .fault
            }
        }

        var level: LogLevel {
            switch self {
            case .debug: .debug
            case .info: .info
            case .notice: .notice
            case .warning: .warning
            case .error: .error
            case .fault: .fault
            }
        }
    }

    /// Platform-neutral names for who wrote an entry (``LogSource``), as tools spell them.
    enum Origin: String, CaseIterable {
        case lantern, system, stdout

        init(_ source: LogSource) {
            self = switch source {
            case .app: .lantern
            case .system: .system
            case .output: .stdout
            }
        }

        var source: LogSource {
            switch self {
            case .lantern: .app
            case .system: .system
            case .stdout: .output
            }
        }
    }

    static func entry(_ entry: LogEntry) -> JSONValue {
        [
            "id": .init(entry.id),
            "time": .init(entry.date),
            "level": .string(Level(entry.level).rawValue),
            "origin": .string(Origin(entry.origin.source).rawValue),
            "subsystem": .string(entry.subsystem),
            "category": .string(entry.category),
            "message": .string(Output.text(entry.message, limit: messageLimit)),
            "location": .init(entry.location),
        ]
    }
}
