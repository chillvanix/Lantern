//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternMCP
import Synchronization
import Testing

/// Talks to an ``MCPServer`` the way a client does, one JSON-RPC line at a time, and collects
/// what it sends back.
final class ServerHarness: Sendable {
    let server: MCPServer
    private let replies: AsyncStream<JSONValue>
    private let pending = Mutex<[JSONValue]>([])
    private let nextID = Mutex(0)

    init(inspector: (any LanternInspector)?) {
        let (replies, continuation) = AsyncStream.makeStream(of: JSONValue.self)
        self.replies = replies
        server = MCPServer(inspector: inspector, version: "test") { line in
            continuation.yield((try? JSONDecoder().decode(JSONValue.self, from: line)) ?? .null)
        }
    }

    /// Sends a raw line and returns the next message the server sends.
    func exchange(_ line: String) async -> JSONValue {
        await server.receive(Data(line.utf8))
        return await nextReply()
    }

    /// Sends a request and waits for the response with its id (other responses are kept for later).
    func request(_ method: String, _ params: JSONValue? = nil) async -> JSONValue {
        let id = nextID.withLock { value in
            value += 1
            return value
        }
        await send(method: method, params: params, id: id)
        return await reply(to: id)
    }

    func send(method: String, params: JSONValue? = nil, id: Int?) async {
        var message: [String: JSONValue] = ["jsonrpc": "2.0", "method": .string(method)]
        if let params { message["params"] = params }
        if let id { message["id"] = .integer(id) }
        await server.receive(Data(JSONValue.object(message).jsonString().utf8))
    }

    func reply(to id: Int) async -> JSONValue {
        if let kept = pending.withLock({ list in list.firstIndex { $0["id"] == .integer(id) }.map { list.remove(at: $0) } }) {
            return kept
        }
        while true {
            let reply = await nextReply()
            if reply["id"] == .integer(id) { return reply }
            pending.withLock { $0.append(reply) }
        }
    }

    /// Calls a tool and returns its result: the decoded JSON text, and whether it is an error.
    func call(_ tool: String, _ arguments: [String: JSONValue] = [:]) async -> ToolReply {
        let response = await request("tools/call", ["name": .string(tool), "arguments": .object(arguments)])
        return ToolReply(response)
    }

    /// The next message the server sends, whatever it answers.
    func nextReply() async -> JSONValue {
        var iterator = replies.makeAsyncIterator()
        return await iterator.next() ?? .null
    }
}

/// A `tools/call` result, unpacked.
struct ToolReply {
    let isError: Bool
    let text: String
    /// The text as JSON (results are JSON; errors are plain sentences, so `nil`).
    let json: JSONValue?

    init(_ response: JSONValue) {
        let result = response["result"]
        isError = result?["isError"] == .bool(true)
        if case .array(let content)? = result?["content"], case .string(let text)? = content.first?["text"] {
            self.text = text
        } else {
            self.text = ""
        }
        json = try? JSONDecoder().decode(JSONValue.self, from: Data(text.utf8))
    }

    subscript(key: String) -> JSONValue? { json?[key] }
}

extension JSONValue {
    var array: [JSONValue] {
        if case .array(let items) = self { items } else { [] }
    }

    var string: String? {
        if case .string(let value) = self { value } else { nil }
    }
}
