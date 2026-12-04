//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// The MCP server for one client: reads JSON-RPC messages, answers `initialize`, `ping`,
/// `tools/list` and `tools/call`, and honours `notifications/cancelled`.
///
/// Calls run concurrently, each in its own task, so a slow one (waiting for the app to list a
/// big folder) doesn't hold up the others; answers go out as they finish, matched by id.
///
/// Why hand-written rather than the official Swift SDK: the protocol surface a tools-only
/// server needs is these four methods over newline-delimited JSON, about as much code as an
/// adapter to the SDK's types would be. Lantern's package then stays free of dependencies,
/// for the SDK product it ships to apps and for the Mac app alike.
public actor MCPServer {
    /// Newest first; a client asking for one of these gets it, any other gets the newest.
    public static let supportedProtocolVersions = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    /// A result longer than this is replaced by an error asking for a narrower query: a model's
    /// context is finite, and a megabyte of JSON is never what it wanted.
    public static let maximumResultLength = 1_048_576

    /// What `tools/call` answers when there is no host to inspect (the bridge, with the app closed).
    public static let offlineMessage = """
        Lantern isn't running. Open Lantern.app on this Mac, then call the tool again. \
        (The MCP bridge talks to the running app; it can't inspect anything on its own.)
        """

    private let toolsByName: [String: Tool]
    private let tools: [Tool]
    private let inspector: (any LanternInspector)?
    private let version: String
    private let send: @Sendable (Data) -> Void
    private var running: [JSONRPC.RequestID: Task<Void, Never>] = [:]

    /// - Parameters:
    ///   - inspector: The host to inspect, or `nil` to answer every tool call with
    ///     ``offlineMessage`` (while still listing the tools).
    ///   - version: Reported as `serverInfo.version`.
    ///   - send: Writes one message (one line, without the newline) to the client.
    public init(
        tools: [Tool] = LanternTools.all, inspector: (any LanternInspector)?, version: String, send: @escaping @Sendable (Data) -> Void
    ) {
        self.tools = tools
        self.toolsByName = Dictionary(tools.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        self.inspector = inspector
        self.version = version
        self.send = send
    }

    /// Handles one line from the client.
    public func receive(_ line: Data) {
        let message: JSONRPC.Incoming
        do {
            message = try JSONRPC.Incoming.parse(line)
        } catch {
            send(JSONRPC.response(id: error.id, error: error.error))
            return
        }
        switch message {
        case .request(let id, let method, let params):
            handle(id: id, method: method, params: params)
        case .notification(let method, let params):
            handleNotification(method, params: params)
        case .response:
            break // This server never sends requests, so there is nothing to match.
        }
    }

    /// Stops every call in progress (the client went away).
    public func cancelAll() {
        running.values.forEach { $0.cancel() }
        running = [:]
    }

    // MARK: - Methods

    private func handle(id: JSONRPC.RequestID, method: String, params: JSONValue?) {
        // Requests before `initialize` are served too: the bridge may have answered the client's
        // `initialize` itself while the app was closed, and the app then sees calls only.
        switch method {
        case "initialize":
            send(JSONRPC.response(id: id, result: initializeResult(params)))
        case "ping":
            send(JSONRPC.response(id: id, result: [:]))
        case "tools/list":
            send(JSONRPC.response(id: id, result: ["tools": .array(tools.map(\.definition))]))
        case "tools/call":
            startCall(id: id, params: params)
        default:
            send(JSONRPC.response(id: id, error: .methodNotFound(method)))
        }
    }

    private func handleNotification(_ method: String, params: JSONValue?) {
        guard method == "notifications/cancelled", let id = JSONRPC.RequestID(params?["requestId"]) else { return }
        // MCP: a cancelled request gets no response; `finish` drops it.
        running[id]?.cancel()
    }

    private func initializeResult(_ params: JSONValue?) -> JSONValue {
        let requested = params?["protocolVersion"].flatMap { if case .string(let version) = $0 { version } else { nil } }
        let agreed = requested.flatMap { Self.supportedProtocolVersions.contains($0) ? $0 : nil } ?? Self.supportedProtocolVersions[0]
        return [
            "protocolVersion": .string(agreed),
            "capabilities": ["tools": ["listChanged": false]],
            "serverInfo": ["name": "lantern", "title": "Lantern", "version": .string(version)],
            "instructions": .string(LanternTools.instructions),
        ]
    }

    // MARK: - Tool calls

    private func startCall(id: JSONRPC.RequestID, params: JSONValue?) {
        guard case .string(let name)? = params?["name"] else {
            send(JSONRPC.response(id: id, error: .invalidParams("tools/call needs the tool's \"name\".")))
            return
        }
        guard let tool = toolsByName[name] else {
            send(JSONRPC.response(id: id, error: .invalidParams("Unknown tool \"\(name)\". tools/list lists the tools.")))
            return
        }
        let arguments: [String: JSONValue]
        switch params?["arguments"] {
        case nil, .null?:
            arguments = [:]
        case .object(let fields)?:
            arguments = fields
        case let other?:
            send(JSONRPC.response(id: id, error: .invalidParams("\"arguments\" must be an object, not \(other.typeName).")))
            return
        }
        guard running[id] == nil else {
            send(JSONRPC.response(id: id, error: .invalidRequest("Request id \(id) is already in use by a call in progress.")))
            return
        }
        let inspector = inspector
        running[id] = Task {
            let outcome = await Self.execute(tool, arguments: arguments, inspector: inspector)
            finish(id, outcome)
        }
    }

    private func finish(_ id: JSONRPC.RequestID, _ outcome: Result<JSONValue, ToolError>) {
        guard let task = running.removeValue(forKey: id), !task.isCancelled else { return }
        send(JSONRPC.response(id: id, result: Self.callResult(outcome)))
    }

    /// Runs a tool on the main actor, where the host's model lives. Every failure becomes a
    /// ``ToolError`` the model can read.
    @MainActor
    private static func execute(_ tool: Tool, arguments: [String: JSONValue], inspector: (any LanternInspector)?) async -> Result<JSONValue, ToolError> {
        guard let inspector else { return .failure(ToolError(offlineMessage)) }
        do {
            try validate(arguments, for: tool)
            return .success(try await tool.run(ToolCall(arguments: ToolArguments(arguments), inspector: inspector)))
        } catch let error as ToolError {
            return .failure(error)
        } catch is CancellationError {
            return .failure(ToolError("The call was cancelled."))
        } catch {
            return .failure(ToolError(error.localizedDescription))
        }
    }

    /// Checks argument names against the schema: required ones present, no unknown ones (a
    /// misspelt filter would otherwise be silently ignored). Types are checked as tools read them.
    private static func validate(_ arguments: [String: JSONValue], for tool: Tool) throws(ToolError) {
        let declared = tool.declaredArguments
        if let unknown = arguments.keys.sorted().first(where: { !declared.all.contains($0) }) {
            let known = declared.all.sorted().joined(separator: ", ")
            throw ToolError("\(tool.name) has no argument `\(unknown)`. It takes: \(known.isEmpty ? "no arguments" : known).")
        }
        if let missing = declared.required.first(where: { arguments[$0] == nil || arguments[$0] == .null }) {
            throw ToolError("Missing the required argument `\(missing)`.")
        }
    }

    /// MCP's `CallToolResult`: the JSON as one text block, or the error message with `isError`.
    private static func callResult(_ outcome: Result<JSONValue, ToolError>) -> JSONValue {
        let (text, isError): (String, Bool) = switch outcome {
        case .success(let value): (value.jsonString(), false)
        case .failure(let error): (error.message, true)
        }
        if !isError, text.utf8.count > maximumResultLength {
            let message = "The result is \(text.utf8.count) bytes, over the \(maximumResultLength)-byte limit. "
                + "Ask for less: a smaller limit, a narrower filter, or fewer bytes."
            return ["content": [["type": "text", "text": .string(message)]], "isError": true]
        }
        return ["content": [["type": "text", "text": .string(text)]], "isError": .bool(isError)]
    }
}
