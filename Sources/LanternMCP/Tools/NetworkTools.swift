//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// The app's recorded HTTP traffic.
enum NetworkTools {
    static let all = [list, get, clear, asCurl]

    /// Longest URL in a list. Some carry whole tokens or queries; `network_get` has them in full.
    static let listedURLLimit = 500

    private static let requestID = Schema.string("Request id from network_list.")

    static let list = Tool(
        name: "network_list",
        title: "List network requests",
        description: """
            Lists recorded HTTP requests matching the filters: the most recent `limit` matches, \
            oldest first, without headers or bodies, and with URLs over 500 characters cut (network_get has it all).
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "method": Schema.string("Only this HTTP method, e.g. POST."),
            "status_min": Schema.integer("Only responses with a status code ≥ this.", minimum: 100, maximum: 599),
            "status_max": Schema.integer("Only responses with a status code ≤ this.", minimum: 100, maximum: 599),
            "outcome": Schema.string(
                "Only failed requests (transport errors and 4xx/5xx) or only pending ones.", oneOf: Outcome.allCases.map(\.rawValue)
            ),
            "host": Schema.string("Only hosts containing this text, case-insensitive."),
            "text": Schema.string("Only URLs or GraphQL operation names containing this text, case-insensitive."),
            "since": Schema.since,
            "limit": Schema.integer("How many to return at most.", minimum: 1, maximum: 500, default: 50),
        ]),
        annotations: .readOnly
    ) { call in
        let arguments = call.arguments
        let minimum = try arguments.integer("status_min", in: 100...599)
        let maximum = try arguments.integer("status_max", in: 100...599)
        if let minimum, let maximum, minimum > maximum {
            throw ToolError("`status_min` (\(minimum)) is above `status_max` (\(maximum)).")
        }
        let query = TransactionQuery(
            method: try arguments.string("method"),
            text: try arguments.string("text"),
            host: try arguments.string("host"),
            statusCodes: (minimum != nil || maximum != nil) ? (minimum ?? 100)...(maximum ?? 599) : nil,
            outcome: try arguments.choice("outcome", as: Outcome.self)?.query,
            since: try arguments.date("since")
        )
        let matches = try call.session().transactions.filter(query.matches)
        let limit = try arguments.integer("limit", in: 1...500) ?? 50
        return Output.tail(matches, limit: limit, key: "requests", summary)
    }

    /// Most bytes of each body `network_get` returns: both bodies, as base64, still fit a
    /// result (1 MB).
    static let bodyLimit = 262_144

    static let get = Tool(
        name: "network_get",
        title: "Get a network request",
        description: """
            One recorded request in full: headers and bodies. Bodies are text when they are UTF-8, \
            else base64, and are cut at max_body_bytes ("truncated": true says so). The app itself \
            may have recorded only the start of a large body ("recorded_partially").
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "request_id": requestID,
            "max_body_bytes": Schema.integer("Longest body to return, per body.", minimum: 0, maximum: bodyLimit, default: 16_384),
        ], required: ["request_id"]),
        annotations: .readOnly
    ) { call in
        let transaction = try find(call)
        let limit = try call.arguments.integer("max_body_bytes", in: 0...bodyLimit) ?? 16_384
        var fields = summaryFields(transaction)
        fields["request_headers"] = Output.headers(transaction.requestHeaders)
        fields["request_body"] = body(transaction.requestBody, limit: limit)
        fields["response_headers"] = Output.headers(transaction.responseHeaders)
        fields["response_body"] = body(transaction.responseBody, limit: limit)
        return .object(fields)
    }

    static let clear = Tool(
        name: "network_clear",
        title: "Clear network requests",
        description: "Deletes every recorded request, in the app and in Lantern. The app must be connected.",
        inputSchema: Schema.object(["session_id": Schema.sessionID]),
        annotations: .destructive(idempotent: true)
    ) { call in
        try await call.session().clearNetworkHistory()
        return ["cleared": true]
    }

    static let asCurl = Tool(
        name: "network_as_curl",
        title: "Request as cURL",
        description: """
            A shell command that repeats a recorded request with curl; headers as recorded, redacted ones included. \
            A body the command can't hold (binary, or recorded only in part) is read from a file; "note" then says so.
            """,
        inputSchema: Schema.object(["session_id": Schema.sessionID, "request_id": requestID], required: ["request_id"]),
        annotations: .readOnly
    ) { call in
        let transaction = try find(call)
        var fields: [String: JSONValue] = ["request_id": .init(transaction.id), "curl": .string(transaction.curlCommand)]
        if let note = transaction.curlNote { fields["note"] = .string(note) }
        return .object(fields)
    }

    // MARK: - Helpers

    enum Outcome: String, CaseIterable {
        case failed, pending

        var query: TransactionQuery.Outcome {
            switch self {
            case .failed: .failed
            case .pending: .pending
            }
        }
    }

    @MainActor private static func find(_ call: ToolCall) throws -> HTTPTransaction {
        let id = try call.arguments.requiredUUID("request_id")
        guard let transaction = try call.session().transactions.first(where: { $0.id == id }) else {
            throw ToolError("This session has no request \(id.uuidString). It may have been cleared; network_list shows what's there.")
        }
        return transaction
    }

    static func summary(_ transaction: HTTPTransaction) -> JSONValue {
        var fields = summaryFields(transaction)
        fields["url"] = .string(Output.text(transaction.url, limit: listedURLLimit))
        fields["redirected_to"] = .init(transaction.redirectedTo.map { Output.text($0, limit: listedURLLimit) })
        return .object(fields)
    }

    private static func summaryFields(_ transaction: HTTPTransaction) -> [String: JSONValue] {
        [
            "request_id": .init(transaction.id),
            "started_at": .init(transaction.startDate),
            "method": .string(transaction.method),
            "url": .string(transaction.url),
            "state": .string(transaction.state.rawValue),
            "status": .init(transaction.statusCode),
            "duration_ms": .init(transaction.duration.map { Int(($0 * 1_000).rounded()) }),
            "response_bytes": .init(transaction.responseBody?.totalSize),
            "error": .init(transaction.errorDescription),
            "redirected_to": .init(transaction.redirectedTo),
            "mock_rule_id": .init(transaction.mockRuleID),
            "graphql_operation": .init(transaction.graphQLOperation),
        ]
    }

    private static func body(_ body: HTTPBody?, limit: Int) -> JSONValue {
        guard let body else { return nil }
        var fields = Output.bytes(body.data, totalSize: body.totalSize, limit: limit)
        fields["content_type"] = .init(body.contentType)
        fields["recorded_partially"] = .bool(body.isTruncated)
        return .object(fields)
    }
}
