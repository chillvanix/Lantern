//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternMCP
import Testing

/// The JSON-RPC and MCP layer: lifecycle, tool listing, dispatch and the errors around them.
@Suite("MCP server protocol", .timeLimit(.minutes(1)))
@MainActor
struct MCPServerTests {
    /// The catalog docs/mcp.md documents; every host implements exactly these.
    nonisolated static let catalog: Set<String> = [
        "list_sessions", "get_overview",
        "defaults_list", "defaults_get", "defaults_set", "defaults_remove",
        "network_list", "network_get", "network_clear", "network_as_curl",
        "mocks_list", "mocks_add", "mocks_update", "mocks_remove", "mocks_set_enabled",
        "logs_query", "logs_clear",
        "files_list", "files_read", "files_delete",
        "database_list", "database_schema", "database_query",
        "push_status", "push_send", "push_clear_delivered",
        "simulator_apps_list", "simulator_relaunch_with_lantern",
    ]

    let harness = ServerHarness(inspector: FakeInspector())

    @Test func initializeAgreesOnASupportedVersion() async {
        let response = await harness.request("initialize", [
            "protocolVersion": "2025-06-18", "capabilities": [:], "clientInfo": ["name": "tests", "version": "1"],
        ])
        let result = response["result"]
        #expect(result?["protocolVersion"] == "2025-06-18")
        #expect(result?["serverInfo"]?["name"] == "lantern")
        #expect(result?["capabilities"]?["tools"] != nil)
        #expect(result?["instructions"]?.string?.contains("list_sessions") == true)
    }

    @Test func initializeOffersTheNewestVersionForAnUnknownOne() async {
        let response = await harness.request("initialize", ["protocolVersion": "1999-01-01"])
        #expect(response["result"]?["protocolVersion"] == .string(MCPServer.supportedProtocolVersions[0]))
    }

    @Test func listsTheWholeCatalogWithSchemasAndHonestHints() async throws {
        let tools = try #require(await harness.request("tools/list")["result"]?["tools"]).array
        let names = Set(tools.compactMap { $0["name"]?.string })
        #expect(names == Self.catalog)
        #expect(tools.count == Self.catalog.count, "no duplicates")
        for tool in tools {
            let name = tool["name"]?.string ?? "?"
            #expect(tool["inputSchema"]?["type"] == "object", "\(name) has an object schema")
            #expect(tool["inputSchema"]?["additionalProperties"] == false, "\(name) refuses unknown arguments")
            #expect(tool["description"]?.string?.isEmpty == false, "\(name) is described")
            let annotations = try #require(tool["annotations"], "\(name) has annotations")
            let readOnly = annotations["readOnlyHint"] == true
            let destructive = annotations["destructiveHint"] == true
            #expect(!(readOnly && destructive), "\(name) can't be both read-only and destructive")
            #expect(annotations["openWorldHint"] == false)
        }
        let hints = Dictionary(uniqueKeysWithValues: tools.map { ($0["name"]?.string ?? "", $0["annotations"]) })
        #expect(hints["files_delete"]??["destructiveHint"] == true)
        #expect(hints["network_list"]??["readOnlyHint"] == true)
        #expect(hints["database_query"]??["readOnlyHint"] == true)
        #expect(hints["mocks_add"]??["idempotentHint"] == false)
    }

    @Test func pingAnswersWithAnEmptyResult() async {
        #expect(await harness.request("ping")["result"] == [:])
    }

    @Test func unknownMethodIsMethodNotFound() async {
        #expect(await harness.request("resources/list")["error"]?["code"] == .integer(-32601))
    }

    @Test func malformedLinesGetJSONRPCErrors() async {
        #expect(await harness.exchange("{not json")["error"]?["code"] == .integer(-32700))
        #expect(await harness.exchange("[]")["error"]?["code"] == .integer(-32600), "an empty batch")
        let wrongVersion = await harness.exchange(#"{"jsonrpc":"1.0","id":7,"method":"ping"}"#)
        #expect(wrongVersion["error"]?["code"] == .integer(-32600))
    }

    /// An id that is there but can't be echoed is a broken request, not a notification:
    /// ignoring it would leave the client waiting for an answer.
    @Test(arguments: ["1.5", "true", "null", #"{"n":1}"#, "[1]"])
    func unusableIDsAreInvalidRequests(id: String) async {
        let reply = await harness.exchange(#"{"jsonrpc":"2.0","id":\#(id),"method":"ping"}"#)
        #expect(reply["error"]?["code"] == .integer(-32600))
        #expect(reply["id"] == .null)
    }

    /// Responses are never answered, whatever their id: an error answering an error would
    /// bounce between the two sides.
    @Test func responsesGetNoAnswerWhateverTheirID() async {
        await harness.server.receive(Data(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"?"}}"#.utf8))
        await harness.server.receive(Data(#"{"jsonrpc":"2.0","id":1.5,"result":{}}"#.utf8))
        await harness.server.receive(Data(#"{"jsonrpc":"2.0","id":"x","result":{}}"#.utf8))
        // The next reply belongs to the ping, so nothing was sent for the responses.
        #expect(await harness.request("ping")["result"] == [:])
    }

    @Test func aBatchIsAnsweredWithOneArray() async throws {
        let reply = await harness.exchange("""
            [{"jsonrpc":"2.0","id":1,"method":"ping"},\
            {"jsonrpc":"2.0","method":"notifications/initialized"},\
            {"jsonrpc":"2.0","id":"x","result":{}},\
            {"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"list_sessions"}},\
            {"jsonrpc":"1.0","id":3,"method":"ping"}]
            """)
        let responses = reply.array
        #expect(responses.count == 3, "the ping, the call and the malformed element; not the notification or the response")
        let byID = Dictionary(responses.map { ($0["id"] ?? .null, $0) }, uniquingKeysWith: { first, _ in first })
        #expect(byID[1]?["result"] == [:])
        #expect(ToolReply(try #require(byID[2])).text.contains("Brew"), "a tool call's answer waits for the call")
        #expect(byID[.null]?["error"]?["code"] == .integer(-32600))
    }

    @Test func aBatchOfNotificationsGetsNoReply() async {
        await harness.server.receive(Data(#"[{"jsonrpc":"2.0","method":"notifications/initialized"}]"#.utf8))
        #expect(await harness.request("ping")["result"] == [:])
    }

    @Test func aCancelledCallInABatchIsLeftOutOfItsAnswer() async {
        let session = FakeSession()
        session.hangs = true
        let harness = ServerHarness(inspector: FakeInspector(sessions: [session]))
        await harness.server.receive(Data("""
            [{"jsonrpc":"2.0","id":51,"method":"tools/call","params":{"name":"files_list"}},\
            {"jsonrpc":"2.0","id":52,"method":"ping"}]
            """.utf8))
        await harness.send(method: "notifications/cancelled", params: ["requestId": 51], id: nil)
        let answer = await harness.nextReply().array
        #expect(answer.map { $0["id"] } == [52])
    }

    @Test func stringIDsAreEchoedExactly() async {
        let reply = await harness.exchange(#"{"jsonrpc":"2.0","id":"abc-1","method":"ping"}"#)
        #expect(reply["id"] == "abc-1")
    }

    @Test func unknownToolIsAProtocolError() async {
        let response = await harness.request("tools/call", ["name": "drop_database"])
        #expect(response["error"]?["code"] == .integer(-32602))
    }

    @Test func argumentsAreCheckedAgainstTheSchema() async {
        let misspelt = await harness.call("network_list", ["limt": 5])
        #expect(misspelt.isError)
        #expect(misspelt.text.contains("`limt`"))
        let missing = await harness.call("network_get")
        #expect(missing.isError)
        #expect(missing.text.contains("`request_id`"))
        let wrongType = await harness.call("network_list", ["limit": "ten"])
        #expect(wrongType.isError)
        #expect(wrongType.text.contains("must be an integer"))
        let outOfRange = await harness.call("network_list", ["limit": 100_000])
        #expect(outOfRange.text.contains("between 1 and 500"))
    }

    @Test func withoutAHostEveryCallSaysLanternIsNotRunning() async {
        let offline = ServerHarness(inspector: nil)
        let tools = await offline.request("tools/list")["result"]?["tools"]?.array ?? []
        #expect(tools.count == Self.catalog.count, "the catalog is listed even offline")
        let reply = await offline.call("list_sessions")
        #expect(reply.isError)
        #expect(reply.text == MCPServer.offlineMessage)
    }

    @Test func notificationsGetNoResponse() async {
        await harness.send(method: "notifications/initialized", id: nil)
        // The next reply belongs to the ping, so nothing was sent for the notification.
        let reply = await harness.request("ping")
        #expect(reply["result"] == [:])
    }

    @Test func cancelledCallsAreNotAnswered() async throws {
        let session = FakeSession()
        session.hangs = true
        let harness = ServerHarness(inspector: FakeInspector(sessions: [session]))
        await harness.send(method: "tools/call", params: ["name": "files_list"], id: 41)
        await harness.send(method: "notifications/cancelled", params: ["requestId": 41], id: nil)
        // Had the call answered, its response would arrive before this one.
        let reply = await harness.request("ping")
        #expect(reply["result"] == [:])
    }

    @Test func callsRunConcurrently() async throws {
        let slow = FakeSession()
        slow.hangs = true
        let harness = ServerHarness(inspector: FakeInspector(sessions: [slow]))
        await harness.send(method: "tools/call", params: ["name": "defaults_list"], id: 900)
        // The waiting call doesn't hold up one that needs no round trip.
        let quick = await harness.call("list_sessions")
        #expect(!quick.isError)
        await harness.server.cancelAll()
    }

    @Test func callsBeyondTheLimitAreToldTheServerIsBusy() async {
        let slow = FakeSession()
        slow.hangs = true
        let harness = ServerHarness(inspector: FakeInspector(sessions: [slow]))
        for id in 0..<MCPServer.maximumConcurrentCalls {
            await harness.send(method: "tools/call", params: ["name": "defaults_list"], id: 1_000 + id)
        }
        let refused = await harness.request("tools/call", ["name": "defaults_list"])
        #expect(refused["error"]?["code"] == .integer(-32000))
        #expect(refused["error"]?["message"]?.string?.contains("busy") == true)
        // Requests that start no call are still served.
        #expect(await harness.request("ping")["result"] == [:])

        // Calls that end free their places.
        await harness.server.cancelAll()
        let accepted = await harness.call("list_sessions")
        #expect(!accepted.isError)
        await harness.server.cancelAll()
    }
}
