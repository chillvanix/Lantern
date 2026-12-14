//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// The JSON-RPC 2.0 MCP uses: requests, notifications and responses, one message or one
/// batch per line. Batches were removed from MCP in 2025-06-18 but are part of 2025-03-26,
/// which Lantern still accepts, so they're served whatever version was agreed: a client that
/// doesn't send them never notices.
public enum JSONRPC {
    /// A request id: JSON-RPC allows a number or a string, echoed back exactly.
    public enum RequestID: Sendable, Hashable, CustomStringConvertible {
        case number(Int)
        case string(String)

        init?(_ value: JSONValue?) {
            switch value {
            case .integer(let number): self = .number(number)
            case .string(let string): self = .string(string)
            default: return nil
            }
        }

        public var description: String {
            switch self {
            case .number(let number): String(number)
            case .string(let string): "\"\(string)\""
            }
        }
    }

    /// What one line holds: a single message, or a batch of them.
    public enum Line: Sendable {
        case message(Incoming)
        /// Each element parsed on its own: one malformed element doesn't spoil the others.
        case batch([Result<Incoming, Failure>])

        /// Parses one line. Throws a ``Failure`` when the line isn't JSON, is an empty batch,
        /// or is a single message that isn't valid JSON-RPC 2.0.
        public static func parse(_ line: Data) throws(Failure) -> Line {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: line) else {
                throw Failure(id: nil, error: .parseError)
            }
            guard case .array(let elements) = value else {
                return .message(try Incoming(value))
            }
            guard !elements.isEmpty else {
                throw Failure(id: nil, error: .invalidRequest("A batch must hold at least one message."))
            }
            return .batch(elements.map { element in Result { () throws(Failure) in try Incoming(element) } })
        }

        /// The messages that parsed, in order: what a relay reads to track requests.
        public var messages: [Incoming] {
            switch self {
            case .message(let message): [message]
            case .batch(let results): results.compactMap { try? $0.get() }
            }
        }
    }

    /// A message from the client, read just far enough to route it.
    public enum Incoming: Sendable {
        case request(id: RequestID, method: String, params: JSONValue?)
        case notification(method: String, params: JSONValue?)
        /// A response to something this side sent. Lantern's server sends no requests, but
        /// the bridge relays the app's responses and needs their ids. `nil` when the id isn't
        /// one this side could have sent (a peer answering a message it couldn't read).
        case response(id: RequestID?)

        /// Reads one message. Throws a ``Failure`` (with the id, when one could be read) for
        /// anything that isn't a JSON-RPC 2.0 request, notification or response.
        ///
        /// A missing `id` makes a notification; an `id` that is there but neither a string nor
        /// an integer (`null`, `1.5`, an object) makes an invalid request, answered with a
        /// `null` id. Treating it as a notification would leave the client waiting forever.
        init(_ value: JSONValue) throws(Failure) {
            guard case .object(let fields) = value, fields["jsonrpc"] == "2.0" else {
                throw Failure(id: nil, error: .invalidRequest("Expected a JSON-RPC 2.0 object."))
            }
            let id = RequestID(fields["id"])
            guard let method = fields["method"] else {
                // Responses are never answered, whatever their id: answering one could only
                // start a loop of errors between the two sides.
                guard fields["result"] != nil || fields["error"] != nil else {
                    throw Failure(id: id, error: .invalidRequest("A message needs a \"method\", or a \"result\" or \"error\"."))
                }
                self = .response(id: id)
                return
            }
            guard case .string(let name) = method else {
                throw Failure(id: id, error: .invalidRequest("\"method\" must be a string."))
            }
            guard let rawID = fields["id"] else {
                self = .notification(method: name, params: fields["params"])
                return
            }
            guard let id else {
                throw Failure(id: nil, error: .invalidRequest("\"id\" must be a string or an integer, not \(rawID.jsonString())."))
            }
            self = .request(id: id, method: name, params: fields["params"])
        }

        /// The request an MCP `notifications/cancelled` names, which will get no response.
        public var cancelledRequestID: RequestID? {
            guard case .notification("notifications/cancelled", let params) = self else { return nil }
            return RequestID(params?["requestId"])
        }
    }

    /// A message that couldn't be handled, with the id to answer it under (if any).
    public struct Failure: Error, Sendable {
        public let id: RequestID?
        public let error: ErrorObject
    }

    /// JSON-RPC's error object. Tool failures are *not* reported this way: MCP wants them
    /// as a tool result with `isError`, so the model can read and act on them.
    public struct ErrorObject: Error, Sendable, Hashable {
        public let code: Int
        public let message: String

        public static let parseError = ErrorObject(code: -32700, message: "Parse error: the line is not valid JSON.")
        public static func invalidRequest(_ detail: String) -> ErrorObject { ErrorObject(code: -32600, message: "Invalid request. \(detail)") }
        public static func methodNotFound(_ method: String) -> ErrorObject { ErrorObject(code: -32601, message: "Method not found: \(method)") }
        public static func invalidParams(_ detail: String) -> ErrorObject { ErrorObject(code: -32602, message: detail) }
        public static func internalError(_ detail: String) -> ErrorObject { ErrorObject(code: -32603, message: detail) }
        /// In the range JSON-RPC leaves to servers (-32000 to -32099).
        public static func serverBusy(_ detail: String) -> ErrorObject { ErrorObject(code: -32000, message: detail) }
    }

    // MARK: - Writing

    /// One line of JSON (no trailing newline) answering `id` with `result`.
    public static func response(id: RequestID, result: JSONValue) -> Data {
        encode(["jsonrpc": "2.0", "id": id.jsonValue, "result": result])
    }

    /// One line of JSON answering `id` (`null` when the id couldn't be read) with an error.
    public static func response(id: RequestID?, error: ErrorObject) -> Data {
        let body: JSONValue = ["code": .integer(error.code), "message": .string(error.message)]
        return encode(["jsonrpc": "2.0", "id": id?.jsonValue ?? .null, "error": body])
    }

    /// One line answering a batch: its responses as a JSON array, in the order given.
    public static func batchResponse(_ responses: [Data]) -> Data {
        var line = Data("[".utf8)
        line.append(contentsOf: responses.joined(separator: Data(",".utf8)))
        line.append(contentsOf: "]".utf8)
        return line
    }

    private static func encode(_ value: JSONValue) -> Data {
        Data(value.jsonString().utf8)
    }
}

extension JSONRPC.RequestID {
    var jsonValue: JSONValue {
        switch self {
        case .number(let number): .integer(number)
        case .string(let string): .string(string)
        }
    }
}
