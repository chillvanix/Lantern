//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// The JSON-RPC 2.0 subset MCP uses: requests, notifications and responses, one per line.
/// Batches were removed from MCP in 2025-06-18, so they're refused like any other malformed
/// message.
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

    /// A message from the client, read just far enough to route it.
    public enum Incoming: Sendable {
        case request(id: RequestID, method: String, params: JSONValue?)
        case notification(method: String, params: JSONValue?)
        /// A response to something this side sent. Lantern's server sends no requests, but
        /// the bridge relays the app's responses and needs their ids.
        case response(id: RequestID)

        /// Parses one line. Throws an ``ErrorObject`` (with the id, when one could be read)
        /// for anything that isn't a single JSON-RPC 2.0 message.
        public static func parse(_ line: Data) throws(Failure) -> Incoming {
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: line) else {
                throw Failure(id: nil, error: .parseError)
            }
            guard case .object(let fields) = value, fields["jsonrpc"] == "2.0" else {
                throw Failure(id: nil, error: .invalidRequest("Expected a single JSON-RPC 2.0 object."))
            }
            let id = RequestID(fields["id"])
            if let method = fields["method"] {
                guard case .string(let name) = method else {
                    throw Failure(id: id, error: .invalidRequest("\"method\" must be a string."))
                }
                if let id { return .request(id: id, method: name, params: fields["params"]) }
                return .notification(method: name, params: fields["params"])
            }
            if let id, fields["result"] != nil || fields["error"] != nil {
                return .response(id: id)
            }
            throw Failure(id: id, error: .invalidRequest("A message needs a \"method\", or a \"result\" or \"error\"."))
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
