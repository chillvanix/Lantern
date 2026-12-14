//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Darwin
import Foundation
import LanternMCP
import Testing

/// The whole path an agent uses: the real `lantern-mcp` binary on stdio, relaying over a Unix
/// socket to a server inspecting a (fake) workspace, as the Mac app runs it.
@Suite("MCP end to end", .serialized, .timeLimit(.minutes(1)))
struct EndToEndTests {
    @Test func agentListsToolsAndReadsSessionsThroughTheBridge() async throws {
        let socketPath = Self.temporarySocketPath()
        let inspector = await FakeInspector()
        let listener = try MCPSocketListener(path: socketPath) { channel in
            Task { await MCPServer.serve(channel, inspector: inspector, version: "e2e") }
        }
        defer { listener.stop() }

        let permissions = try FileManager.default.attributesOfItem(atPath: socketPath)[.posixPermissions] as? Int
        #expect(permissions == 0o600, "only this user may connect")

        let agent = try Agent(socketPath: socketPath)
        defer { agent.stop() }

        let initialized = try await agent.request(id: 1, "initialize", ["protocolVersion": "2025-06-18", "capabilities": [:]])
        #expect(initialized["result"]?["serverInfo"]?["version"] == "e2e", "answered by the app, not by the bridge")
        agent.notify("notifications/initialized")

        let tools = try await agent.request(id: 2, "tools/list")["result"]?["tools"]?.array ?? []
        #expect(Set(tools.compactMap { $0["name"]?.string }) == MCPServerTests.catalog)

        let reply = ToolReply(try await agent.request(id: 3, "tools/call", ["name": "list_sessions", "arguments": [:]]))
        #expect(!reply.isError, "\(reply.text)")
        #expect(reply["sessions"]?.array.first?["app_name"] == "Brew")
    }

    @Test func withLanternClosedTheBridgeExplainsInsteadOfFailing() async throws {
        let agent = try Agent(socketPath: Self.temporarySocketPath())
        defer { agent.stop() }

        let initialized = try await agent.request(id: 1, "initialize", ["protocolVersion": "2025-06-18"])
        #expect(initialized["result"]?["serverInfo"]?["name"] == "lantern")
        let tools = try await agent.request(id: 2, "tools/list")["result"]?["tools"]?.array ?? []
        #expect(tools.count == MCPServerTests.catalog.count)

        let reply = ToolReply(try await agent.request(id: 3, "tools/call", ["name": "list_sessions"]))
        #expect(reply.isError)
        #expect(reply.text.contains("Lantern isn't running"))
    }

    @Test func aCallInFlightWhenLanternQuitsGetsAnError() async throws {
        let socketPath = Self.temporarySocketPath()
        // An "app" that reads one request and quits without answering.
        let listener = try MCPSocketListener(path: socketPath) { channel in
            Task {
                var lines = channel.lines.makeAsyncIterator()
                _ = try? await lines.next()
                channel.close()
            }
        }
        defer { listener.stop() }
        let agent = try Agent(socketPath: socketPath)
        defer { agent.stop() }

        let reply = try await agent.request(id: 1, "tools/call", ["name": "list_sessions"])
        #expect(reply["error"]?["code"] == .integer(-32603))
        #expect(reply["error"]?["message"]?.string?.contains("Lantern quit") == true)
    }

    /// An agent may write its requests and close stdin at once: the bridge answers them all,
    /// waiting for the app, before it exits.
    @Test func aOneShotClientGetsEveryAnswerBeforeTheBridgeExits() async throws {
        let socketPath = Self.temporarySocketPath()
        let inspector = await FakeInspector()
        let listener = try MCPSocketListener(path: socketPath) { channel in
            Task { await MCPServer.serve(channel, inspector: inspector, version: "e2e") }
        }
        defer { listener.stop() }

        let output = try Agent.runToCompletion(socketPath: socketPath, input: """
            {"jsonrpc":"2.0","id":1,"method":"ping"}
            {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_sessions"}}

            """)
        let replies = try output.split(separator: UInt8(ascii: "\n")).map { try JSONDecoder().decode(JSONValue.self, from: Data($0)) }
        #expect(replies.map { $0["id"] } == [1, 2])
        #expect(!ToolReply(replies[1]).isError, "answered by the app")
    }

    @Test func aOneShotPingWithLanternClosedIsAnswered() throws {
        let output = try Agent.runToCompletion(socketPath: Self.temporarySocketPath(), input: #"{"jsonrpc":"2.0","id":1,"method":"ping"}"# + "\n")
        #expect(String(decoding: output, as: UTF8.self) == #"{"id":1,"jsonrpc":"2.0","result":{}}"# + "\n")
    }

    @Test func aSecondServerOnTheSameSocketIsRefused() throws {
        let socketPath = Self.temporarySocketPath()
        let first = try MCPSocketListener(path: socketPath) { _ in }
        defer { first.stop() }
        #expect(throws: (any Error).self) { try MCPSocketListener(path: socketPath) { _ in } }
    }

    /// Short enough for `sockaddr_un` (104 bytes), unique per test.
    static func temporarySocketPath() -> String {
        FileManager.default.temporaryDirectory.appending(path: "lantern-\(UUID().uuidString.prefix(8)).sock").path
    }
}

/// An MCP client: runs the bridge binary and speaks JSON-RPC over its stdin and stdout.
private final class Agent {
    private let process: Process
    private let channel: LineChannel
    private let input: Pipe
    private let output: Pipe

    init(socketPath: String) throws {
        process = Process()
        process.executableURL = try Self.bridgeURL()
        process.environment = [MCPEndpoint.environmentKey: socketPath]
        input = Pipe()
        output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        channel = LineChannel(
            readDescriptor: output.fileHandleForReading.fileDescriptor,
            writeDescriptor: input.fileHandleForWriting.fileDescriptor,
            ownsDescriptors: false, label: "agent"
        )
    }

    func request(id: Int, _ method: String, _ params: JSONValue = [:]) async throws -> JSONValue {
        channel.send(Data(JSONValue.object(["jsonrpc": "2.0", "id": .integer(id), "method": .string(method), "params": params]).jsonString().utf8))
        for try await line in channel.lines {
            let message = try JSONDecoder().decode(JSONValue.self, from: line)
            if message["id"] == .integer(id) { return message }
        }
        throw FakeError("The bridge closed stdout before answering \(method).")
    }

    func notify(_ method: String) {
        channel.send(Data(JSONValue.object(["jsonrpc": "2.0", "method": .string(method)]).jsonString().utf8))
    }

    func stop() {
        try? input.fileHandleForWriting.close() // EOF on stdin: the bridge exits.
        process.waitUntilExit()
    }

    /// Runs the bridge with `input` on stdin, closed right after (`printf … | lantern-mcp`),
    /// and returns all it wrote to stdout.
    static func runToCompletion(socketPath: String, input: String) throws -> Data {
        let process = Process()
        process.executableURL = try bridgeURL()
        process.environment = [MCPEndpoint.environmentKey: socketPath]
        let stdin = Pipe()
        let stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        try process.run()
        try stdin.fileHandleForWriting.write(contentsOf: Data(input.utf8))
        try stdin.fileHandleForWriting.close()
        let output = stdout.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return output
    }

    /// `lantern-mcp` is built next to the test bundle (the test target depends on it).
    private static func bridgeURL() throws -> URL {
        var info = Dl_info()
        guard dladdr(#dsohandle, &info) != 0, let path = info.dli_fname else { throw FakeError("Can't locate the test binary.") }
        var directory = URL(filePath: String(cString: path)).deletingLastPathComponent()
        while directory.path != "/" {
            let candidate = directory.appending(path: "lantern-mcp")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            directory.deleteLastPathComponent()
        }
        throw FakeError("lantern-mcp wasn't built next to the tests.")
    }
}
