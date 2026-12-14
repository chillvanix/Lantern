//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// The MCP server for one client: reads JSON-RPC messages, answers `initialize`, `ping`,
/// `tools/list` and `tools/call`, and honours `notifications/cancelled`.
///
/// Calls run concurrently, each in its own task, so a slow one (waiting for the app to list a
/// big folder) doesn't hold up the others; answers go out as they finish, matched by id. At
/// most ``maximumConcurrentCalls`` run at once: a client firing calls faster than the app
/// answers gets told the server is busy rather than piling up work without bound.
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

    /// Tool calls one client may have running at once. Far above what an agent does (a few in
    /// parallel); low enough that a runaway loop can't queue thousands of requests to the app.
    public static let maximumConcurrentCalls = 32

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
    private var running: [JSONRPC.RequestID: RunningCall] = [:]
    /// Batches still waiting for some of their answers, by the number each was given on arrival.
    private var batches: [Int: PendingBatch] = [:]
    private var nextBatch = 0

    /// Where a request's answer goes: straight to the client, or into the batch it came in,
    /// which is answered as one array when its last request is.
    private enum ReplyTo {
        case client
        case batch(Int)
    }

    private struct RunningCall {
        let task: Task<Void, Never>
        let replyTo: ReplyTo
    }

    private struct PendingBatch {
        /// Requests in the batch not answered yet.
        var remaining: Int
        var responses: [Data] = []
    }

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

    /// Handles one line from the client: one message, or a batch of them.
    public func receive(_ line: Data) {
        do {
            switch try JSONRPC.Line.parse(line) {
            case .message(let message):
                receive(message, replyTo: .client)
            case .batch(let results):
                receive(batch: results)
            }
        } catch {
            send(JSONRPC.response(id: error.id, error: error.error))
        }
    }

    /// Stops every call in progress (the client went away).
    public func cancelAll() {
        running.values.forEach { $0.task.cancel() }
        running = [:]
        batches = [:]
    }

    /// Returns once the calls in progress have finished. The bridge awaits this after its
    /// client closes stdin, so answers still being worked out are sent before it exits.
    public func waitForCallsInProgress() async {
        while let call = running.values.first {
            await call.task.value
        }
    }

    private func receive(_ message: JSONRPC.Incoming, replyTo: ReplyTo) {
        switch message {
        case .request(let id, let method, let params):
            handle(id: id, method: method, params: params, replyTo: replyTo)
        case .notification:
            if let cancelled = message.cancelledRequestID, let call = running[cancelled] {
                // MCP: a cancelled request gets no response; `finish` drops it.
                call.task.cancel()
            }
        case .response:
            break // This server never sends requests, so there is nothing to match.
        }
    }

    /// JSON-RPC batches: every request and every malformed element is answered, notifications
    /// and responses aren't, and the answers go out together as one array. A batch of
    /// notifications only gets no reply at all.
    private func receive(batch results: [Result<JSONRPC.Incoming, JSONRPC.Failure>]) {
        let answered = results.count { result in
            switch result {
            case .success(.request), .failure: true
            case .success(.notification), .success(.response): false
            }
        }
        let batch = nextBatch
        nextBatch += 1
        if answered > 0 { batches[batch] = PendingBatch(remaining: answered) }
        for result in results {
            switch result {
            case .success(let message): receive(message, replyTo: .batch(batch))
            case .failure(let failure): reply(JSONRPC.response(id: failure.id, error: failure.error), to: .batch(batch))
            }
        }
    }

    /// Sends one answer where it belongs; `nil` settles a batch's request without an answer
    /// (a cancelled call).
    private func reply(_ response: Data?, to destination: ReplyTo) {
        switch destination {
        case .client:
            if let response { send(response) }
        case .batch(let id):
            guard var batch = batches[id] else { return } // Cancelled with the connection.
            if let response { batch.responses.append(response) }
            batch.remaining -= 1
            if batch.remaining > 0 {
                batches[id] = batch
            } else {
                batches[id] = nil
                if !batch.responses.isEmpty { send(JSONRPC.batchResponse(batch.responses)) }
            }
        }
    }

    // MARK: - Methods

    private func handle(id: JSONRPC.RequestID, method: String, params: JSONValue?, replyTo: ReplyTo) {
        // Requests before `initialize` are served too: the bridge may have answered the client's
        // `initialize` itself while the app was closed, and the app then sees calls only.
        switch method {
        case "initialize":
            reply(JSONRPC.response(id: id, result: initializeResult(params)), to: replyTo)
        case "ping":
            reply(JSONRPC.response(id: id, result: [:]), to: replyTo)
        case "tools/list":
            reply(JSONRPC.response(id: id, result: ["tools": .array(tools.map(\.definition))]), to: replyTo)
        case "tools/call":
            startCall(id: id, params: params, replyTo: replyTo)
        default:
            reply(JSONRPC.response(id: id, error: .methodNotFound(method)), to: replyTo)
        }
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

    private func startCall(id: JSONRPC.RequestID, params: JSONValue?, replyTo: ReplyTo) {
        let call: (tool: Tool, arguments: [String: JSONValue])
        switch Self.parseCall(params, toolsByName: toolsByName) {
        case .success(let parsed):
            call = parsed
        case .failure(let error):
            reply(JSONRPC.response(id: id, error: error), to: replyTo)
            return
        }
        guard running[id] == nil else {
            reply(JSONRPC.response(id: id, error: .invalidRequest("Request id \(id) is already in use by a call in progress.")), to: replyTo)
            return
        }
        guard running.count < Self.maximumConcurrentCalls else {
            let message = "The server is busy: \(running.count) tool calls are in progress. Wait for some to finish, then retry."
            reply(JSONRPC.response(id: id, error: .serverBusy(message)), to: replyTo)
            return
        }
        let inspector = inspector
        let task = Task {
            let outcome = await Self.execute(call.tool, arguments: call.arguments, inspector: inspector)
            finish(id, outcome)
        }
        running[id] = RunningCall(task: task, replyTo: replyTo)
    }

    /// The tool and arguments a `tools/call` names, or the protocol error refusing it.
    private static func parseCall(
        _ params: JSONValue?, toolsByName: [String: Tool]
    ) -> Result<(tool: Tool, arguments: [String: JSONValue]), JSONRPC.ErrorObject> {
        guard case .string(let name)? = params?["name"] else {
            return .failure(.invalidParams("tools/call needs the tool's \"name\"."))
        }
        guard let tool = toolsByName[name] else {
            return .failure(.invalidParams("Unknown tool \"\(name)\". tools/list lists the tools."))
        }
        switch params?["arguments"] {
        case nil, .null?:
            return .success((tool, [:]))
        case .object(let fields)?:
            return .success((tool, fields))
        case let other?:
            return .failure(.invalidParams("\"arguments\" must be an object, not \(other.typeName)."))
        }
    }

    private func finish(_ id: JSONRPC.RequestID, _ outcome: Result<JSONValue, ToolError>) {
        guard let call = running.removeValue(forKey: id) else { return } // Cancelled with the connection.
        // A cancelled call gets no answer, but still settles its place in a batch.
        reply(call.task.isCancelled ? nil : JSONRPC.response(id: id, result: Self.callResult(outcome)), to: call.replyTo)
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
