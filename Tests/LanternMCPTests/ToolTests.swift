//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import LanternMCP
import SQLite3
import Testing

/// What each tool asks of the host and how it reports the answer.
@Suite("MCP tools", .timeLimit(.minutes(1)))
@MainActor
struct ToolTests {
    let session = FakeSession()
    let inspector: FakeInspector
    let harness: ServerHarness

    init() {
        inspector = FakeInspector(sessions: [session])
        harness = ServerHarness(inspector: inspector)
    }

    // MARK: Sessions

    @Test func listSessionsPutsConnectedAppsFirst() async throws {
        let gone = FakeSession(appName: "Old")
        gone.state = .disconnected(reason: "App quit")
        inspector.sessions = [gone, session]
        let sessions = try #require(await harness.call("list_sessions")["sessions"]).array
        #expect(sessions.map { $0["app_name"] } == ["Brew", "Old"])
        #expect(sessions[0]["platform"] == "ios")
        #expect(sessions[0]["session_id"] == .string(session.id.uuidString))
        #expect(sessions[1]["disconnect_reason"] == "App quit")
        #expect(sessions[1]["connected_since"] != nil, "keys are present even when empty")
    }

    @Test func sessionIsRequiredWhenSeveralAppsAreConnected() async {
        inspector.sessions = [session, FakeSession(appName: "Other")]
        let reply = await harness.call("get_overview")
        #expect(reply.isError)
        #expect(reply.text.contains("pass session_id"))
        #expect(reply.text.contains(session.id.uuidString))
        let chosen = await harness.call("get_overview", ["session_id": .string(session.id.uuidString)])
        #expect(chosen["session"]?["app_name"] == "Brew")
    }

    @Test func unknownSessionIDIsExplained() async {
        let reply = await harness.call("get_overview", ["session_id": .string(UUID().uuidString)])
        #expect(reply.isError && reply.text.contains("list_sessions"))
    }

    @Test func overviewCountsWhatWasRecorded() async {
        session.transactions = [
            HTTPTransaction(url: "https://a.test", method: "GET", state: .completed, statusCode: 500),
            HTTPTransaction(url: "https://a.test", method: "GET", state: .pending),
        ]
        session.logEntries = [LogEntry(level: .fault, subsystem: "", category: "", message: "", origin: .lantern)]
        let counts = await harness.call("get_overview")["counts"]
        #expect(counts?["requests"] == 2)
        #expect(counts?["failed_requests"] == 1)
        #expect(counts?["pending_requests"] == 1)
        #expect(counts?["error_log_entries"] == 1)
    }

    // MARK: Defaults

    @Test func defaultsValuesKeepTheirTypes() async {
        session.defaults[nil] = [
            DefaultsEntry(key: "count", value: .integer(1)),
            DefaultsEntry(key: "ratio", value: .double(1)),
            DefaultsEntry(key: "flag", value: .bool(true)),
            DefaultsEntry(key: "token", value: .data(Data([0xFF, 0x00]))),
        ]
        let entries = await harness.call("defaults_get")["entries"]?.array ?? []
        let values = Dictionary(uniqueKeysWithValues: entries.map { ($0["key"]?.string ?? "", $0["value"]) })
        #expect(values["count"] == ["type": "integer", "value": 1])
        #expect(values["ratio"] == ["type": "double", "value": 1], "JSON writes 1.0 as 1; the type keeps it a double")
        #expect(values["flag"] == ["type": "bool", "value": true])
        #expect(values["token"] == ["type": "data", "value": "/wA="])
    }

    @Test func defaultsListShowsTheStandardSuiteAndNamedOnes() async {
        session.defaults = [nil: [DefaultsEntry(key: "a", value: .string("b"))], "group.brew": []]
        let suites = await harness.call("defaults_list")["suites"]?.array ?? []
        #expect(suites.count == 2)
        #expect(suites[0]["is_standard"] == true && suites[0]["keys"] == 1)
        #expect(suites[1]["suite"] == "group.brew")
    }

    @Test func defaultsSetParsesTypedValues() async {
        let date = await harness.call("defaults_set", [
            "key": "lastSync", "suite": "group.brew", "value": ["type": "date", "value": "2026-05-01T12:00:00Z"],
        ])
        #expect(!date.isError, "\(date.text)")
        #expect(session.defaults["group.brew"]?.first?.value == .date(Date(timeIntervalSince1970: 1_777_636_800)))

        _ = await harness.call("defaults_set", ["key": "config", "value": ["type": "dictionary", "value": [
            "retries": ["type": "integer", "value": 3], "beta": ["type": "bool", "value": true],
        ]]])
        #expect(session.defaults[nil]?.first { $0.key == "config" }?.value == .dictionary(["retries": .integer(3), "beta": .bool(true)]))

        let plain = await harness.call("defaults_set", ["key": "x", "value": ["type": "array", "value": [1, 2]]])
        #expect(plain.isError && plain.text.contains("item 0 of `value`"), "members are typed too")

        let mismatch = await harness.call("defaults_set", ["key": "x", "value": ["type": "integer", "value": "seven"]])
        #expect(mismatch.isError && mismatch.text.contains("integer"))
    }

    /// Regression: members of arrays and dictionaries went out as plain JSON and came back
    /// typed by their JSON type, so a round trip turned dates and data into strings and a
    /// whole double into an integer, and reported success.
    @Test func defaultsRoundTripKeepsMemberTypes() async throws {
        let value = PlistValue.dictionary([
            "seen": .date(Date(timeIntervalSince1970: 1_777_636_800.25)),
            "token": .data(Data([0xFF, 0x00])),
            "ratio": .double(1),
            "unset": .double(.nan),
            "limit": .double(-.infinity),
            "tags": .array([.string("a"), .array([.integer(1), .bool(false)])]),
        ])
        session.defaults[nil] = [DefaultsEntry(key: "state", value: value)]

        let read = await harness.call("defaults_get", ["key": "state"])
        let members = try #require(read["value"]?["value"])
        #expect(members["ratio"] == ["type": "double", "value": 1])
        #expect(members["token"] == ["type": "data", "value": "/wA="])
        #expect(members["seen"]?["type"] == "date")
        #expect(members["limit"] == ["type": "double", "value": "-Infinity"])
        session.defaults[nil] = []

        let written = await harness.call("defaults_set", ["key": "state", "value": try #require(read["value"])])

        #expect(!written.isError, "\(written.text)")
        let stored = try #require(session.defaults[nil]?.first { $0.key == "state" }?.value)
        #expect(stored.isEquivalent(to: value))
        #expect(written["value"] == read["value"])
    }

    @Test func defaultsCutLargeValuesAndRefuseToWriteThemBack() async throws {
        let long = String(repeating: "a", count: 100)
        session.defaults[nil] = [
            DefaultsEntry(key: "cache", value: .array([.string(long), .data(Data(count: 100))])),
            DefaultsEntry(key: "short", value: .string("ok")),
        ]

        let reply = await harness.call("defaults_get", ["max_value_bytes": 10])

        let entries = reply["entries"]?.array ?? []
        let members = try #require(entries.first?["value"]?["value"]?.array)
        #expect(members[0] == ["type": "string", "value": "aaaaaaaaaa", "size": 100, "returned_bytes": 10, "truncated": true])
        #expect(members[1]["type"] == "data" && members[1]["returned_bytes"] == 10)
        #expect(entries.first?["value_truncated"] == true)
        #expect(entries.last?["value_truncated"] == false)
        #expect(entries.last?["value"] == ["type": "string", "value": "ok"])

        let writeBack = await harness.call("defaults_set", ["key": "cache", "value": try #require(entries.first?["value"])])
        #expect(writeBack.isError && writeBack.text.contains("max_value_bytes"))
    }

    /// Every key of a suite at once used to be up to 400 KB, most of a model's context.
    @Test func defaultsNameTheKeysThatDoNotFit() async {
        session.defaults[nil] = (0..<20).map { DefaultsEntry(key: "big\($0 + 10)", value: .string(String(repeating: "a", count: 10_000))) }
            + [DefaultsEntry(key: "small", value: .bool(true))]
        let reply = await harness.call("defaults_get")
        #expect(reply.text.utf8.count < 45_000)
        #expect(reply["total_keys"] == 21 && reply["truncated"] == true)
        #expect(reply["entries"]?.array.count == 5 && reply["omitted_keys"]?.array.count == 16)
        #expect(reply["entries"]?.array.last?["key"] == "small")
        let one = await harness.call("defaults_get", ["key": "big29"])
        #expect(one["value_truncated"] == false)
    }

    @Test func networkListCutsLongURLs() async throws {
        let url = "https://api.test/?token=" + String(repeating: "x", count: 5_000)
        session.transactions = [HTTPTransaction(url: url, method: "GET")]
        let listed = await harness.call("network_list")
        let row = try #require(listed["requests"]?.array.first)
        #expect(row["url"]?.string?.hasSuffix("more characters]") == true && listed.text.count < 1_500)
        #expect(await harness.call("network_get", ["request_id": try #require(row["request_id"])])["url"] == .string(url))
    }

    @Test func defaultsRemoveSaysWhetherTheKeyExisted() async {
        session.defaults[nil] = [DefaultsEntry(key: "onboarded", value: .bool(true))]
        #expect(await harness.call("defaults_remove", ["key": "onboarded"])["removed"] == true)
        #expect(await harness.call("defaults_remove", ["key": "onboarded"])["removed"] == false)
    }

    // MARK: Network

    @Test func networkListFiltersAndReturnsTheMostRecentMatches() async {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        session.transactions = (0..<10).map { index in
            HTTPTransaction(
                startDate: start.addingTimeInterval(Double(index)), url: "https://api.test/items/\(index)",
                method: index.isMultiple(of: 2) ? "GET" : "POST", state: .completed, statusCode: index < 5 ? 200 : 404
            )
        }
        let reply = await harness.call("network_list", ["method": "get", "status_min": 400, "limit": 2])
        #expect(reply["total_matches"] == 2) // items 6 and 8
        let urls = reply["requests"]?.array.compactMap { $0["url"]?.string }
        #expect(urls == ["https://api.test/items/6", "https://api.test/items/8"])

        let recent = await harness.call("network_list", ["since": "2023-11-14T22:13:28Z", "limit": 3])
        #expect(recent["total_matches"] == 2)
        #expect(recent["returned"] == 2)

        let inverted = await harness.call("network_list", ["status_min": 500, "status_max": 400])
        #expect(inverted.isError)
    }

    @Test func networkGetCutsBodiesAndSaysSo() async throws {
        let body = String(repeating: "é", count: 100) // 200 bytes of two-byte characters
        let transaction = HTTPTransaction(
            url: "https://api.test/menu", method: "GET",
            requestHeaders: [HTTPHeader(name: "Accept", value: "application/json")], state: .completed, statusCode: 200,
            responseBody: HTTPBody(data: Data(body.utf8), totalSize: 5_000, contentType: "text/plain")
        )
        session.transactions = [transaction]
        let reply = await harness.call("network_get", ["request_id": .string(transaction.id.uuidString), "max_body_bytes": 101])
        let response = try #require(reply["response_body"])
        #expect(response["encoding"] == "utf8", "a cut inside a character still reads as text")
        #expect(response["content"]?.string == String(repeating: "é", count: 50))
        #expect(response["truncated"] == true)
        #expect(response["size"] == 5_000)
        #expect(response["recorded_partially"] == true)
        #expect(reply["request_headers"]?.array.first?["name"] == "Accept")
        #expect(reply["request_body"] == .null)
    }

    @Test func bodiesAreCappedBelowTheResultLimit() async {
        let transaction = HTTPTransaction(url: "https://api.test/a", method: "GET")
        session.transactions = [transaction]
        let reply = await harness.call("network_get", ["request_id": .string(transaction.id.uuidString), "max_body_bytes": 1_048_576])
        #expect(reply.isError && reply.text.contains("max_body_bytes"))
    }

    @Test func networkAsCurlAndUnknownRequests() async {
        let transaction = HTTPTransaction(url: "https://api.test/a", method: "DELETE")
        session.transactions = [transaction]
        let curl = await harness.call("network_as_curl", ["request_id": .string(transaction.id.uuidString)])
        #expect(curl["curl"]?.string?.hasPrefix("curl \\\n  -X 'DELETE'") == true)
        let missing = await harness.call("network_get", ["request_id": .string(UUID().uuidString)])
        #expect(missing.isError && missing.text.contains("network_list"))
    }

    @Test func clearingNeedsAConnectedApp() async {
        session.transactions = [HTTPTransaction(url: "https://a.test", method: "GET")]
        #expect(await harness.call("network_clear")["cleared"] == true)
        #expect(session.transactions.isEmpty)
        session.state = .disconnected(reason: nil)
        let reply = await harness.call("logs_clear", ["session_id": .string(session.id.uuidString)])
        #expect(reply.isError && reply.text.contains("isn't connected"))
    }

    // MARK: Logs

    @Test func logsQueryFiltersAndCutsLongMessages() async {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        session.logEntries = [
            LogEntry(date: start, level: .debug, subsystem: "app", category: "Net", message: "GET /menu", origin: .osLog),
            LogEntry(date: start + 1, level: .error, subsystem: "app", category: "Checkout", message: "declined", origin: .lantern),
            LogEntry(date: start + 2, level: .warning, subsystem: "", category: "", message: String(repeating: "x", count: 5_000), origin: .standardOutput),
        ]
        let errors = await harness.call("logs_query", ["min_level": "warning"])
        #expect(errors["total_matches"] == 2)
        let fromStdout = await harness.call("logs_query", ["origin": "stdout"])
        let message = fromStdout["entries"]?.array.first?["message"]?.string ?? ""
        #expect(message.hasSuffix("… [truncated: 4500 more characters]"))
        let whole = await harness.call("logs_query", ["origin": "stdout", "max_message_chars": 5_000])
        #expect(whole["entries"]?.array.first?["message"]?.string?.count == 5_000)
        #expect(fromStdout["entries"]?.array.first?["origin"] == "stdout")
        let unknownLevel = await harness.call("logs_query", ["min_level": "critical"])
        #expect(unknownLevel.isError && unknownLevel.text.contains("\"fault\""))
    }

    // MARK: Files

    @Test func filesListReadAndDelete() async {
        session.files = ["Documents/notes.txt": Data("hello".utf8), "Documents/photo.bin": Data([0xFF, 0xD8, 0xFF])]
        let root = await harness.call("files_list")
        #expect(root["items"]?.array.first?["path"] == "Documents")
        #expect(root["items"]?.array.first?["is_directory"] == true)

        let text = await harness.call("files_read", ["path": "Documents/notes.txt"])
        #expect(text["encoding"] == "utf8" && text["content"] == "hello")
        let binary = await harness.call("files_read", ["path": "Documents/photo.bin"])
        #expect(binary["encoding"] == "base64" && binary["content"] == "/9j/")
        let forced = await harness.call("files_read", ["path": "Documents/notes.txt", "encoding": "base64", "max_bytes": 2])
        #expect(forced["content"] == "aGU=" && forced["truncated"] == true)

        #expect(await harness.call("files_delete", ["path": "Documents/notes.txt"])["deleted"] == "Documents/notes.txt")
        #expect(session.files["Documents/notes.txt"] == nil)
        let root2 = await harness.call("files_delete", ["path": "/"])
        #expect(root2.isError && root2.text.contains("sandbox root"))
        let missing = await harness.call("files_read", ["path": "nope"])
        #expect(missing.isError && missing.text.contains("couldn’t be opened"))
    }

    /// "truncated" used to be the end of it: there was no way to ask for the rest.
    @Test func aCutFileCanBeReadOn() async {
        session.files = ["log.txt": Data("кава і чай".utf8)]
        let first = await harness.call("files_read", ["path": "log.txt", "max_bytes": 10])
        #expect(first["content"] == "кава " && first["returned_bytes"] == 9 && first["truncated"] == true)
        let rest = await harness.call("files_read", ["path": "log.txt", "offset": 9])
        #expect(rest["content"] == "і чай" && rest["truncated"] == false && rest["offset"] == 9)
        let past = await harness.call("files_read", ["path": "log.txt", "offset": 100])
        #expect(past.isError && past.text.contains("past the end"))
    }

    @Test func aLongListingCanBeReadOn() async {
        for index in 0..<1_200 { session.files["f\(1_000 + index)"] = Data() }
        let first = await harness.call("files_list")
        #expect(first["items"]?.array.count == 1_000 && first["truncated"] == true)
        let rest = await harness.call("files_list", ["offset": 1_000])
        #expect(rest["items"]?.array.count == 200 && rest["truncated"] == false && rest["total_items"] == 1_200)
    }

    @Test func anUnconfirmedDeleteIsReportedAsUnknown() async {
        session.files = ["Documents/big": Data()]
        session.failure = SessionError.deleteUnconfirmed(appName: "Brew", path: "Documents/big")

        let reply = await harness.call("files_delete", ["path": "Documents/big"])

        #expect(reply.isError && reply.text.contains("unknown") && reply.text.contains("files_list"))
    }

    @Test func readsAreCappedBelowTheResultLimit() async {
        session.files = ["a.bin": Data(count: 16)]
        let reply = await harness.call("files_read", ["path": "a.bin", "max_bytes": 1_048_576])
        #expect(reply.isError && reply.text.contains("max_bytes"))
    }

    // MARK: Databases

    @Test func databaseListSchemaAndQuery() async throws {
        let container = FileManager.default.temporaryDirectory.appending(path: "LanternMCP-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: container.appending(path: "Library"), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        #expect(sqlite3_open(container.appending(path: "Library/default.store").path, &handle) == SQLITE_OK)
        sqlite3_exec(handle, """
            CREATE TABLE ZORDER (Z_PK INTEGER PRIMARY KEY, ZNAME TEXT, ZPRICE REAL, ZPHOTO BLOB);
            CREATE TABLE Z_METADATA (Z_VERSION INTEGER);
            INSERT INTO ZORDER (ZNAME, ZPRICE, ZPHOTO) VALUES ('Flat White', 4.8, x'FFD8'), ('\(String(repeating: "a", count: 1_500))', NULL, NULL);
            """, nil, nil, nil)
        sqlite3_close(handle)
        session.databaseContainer = container

        let list = await harness.call("database_list")
        #expect(list["databases"]?.array.first?["path"] == "Library/default.store")

        let schema = await harness.call("database_schema", ["path": "Library/default.store"])
        let tables = try #require(schema["tables"]?.array)
        #expect(tables.map { $0["name"] } == ["Z_METADATA", "ZORDER"])
        #expect(tables.map { $0["internal"] } == [true, false])
        #expect(tables.last?["row_count"] == 2)

        let rows = await harness.call("database_query", ["path": "Library/default.store", "sql": "SELECT ZNAME, ZPRICE, ZPHOTO FROM ZORDER", "max_rows": 1])
        #expect(rows["columns"] == ["ZNAME", "ZPRICE", "ZPHOTO"])
        #expect(rows["rows"]?.array.first?.array.prefix(2) == ["Flat White", 4.8])
        #expect(rows["rows"]?.array.first?.array.last?["content"] == "/9g=")
        #expect(rows["has_more_rows"] == true)

        let long = await harness.call("database_query", ["path": "Library/default.store", "sql": "SELECT ZNAME FROM ZORDER WHERE ZPRICE IS NULL"])
        #expect(long["rows"]?.array.first?.array.first?.string?.hasSuffix("[truncated: 500 more characters]") == true)

        // 1000 rows of 1000 characters would be over the 1 MB a result may take: fewer rows come back.
        let wide = await harness.call("database_query", [
            "path": "Library/default.store", "max_rows": 1_000,
            "sql": "WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n LIMIT 1000) SELECT printf('%.1000c', 'x') FROM n",
        ])
        #expect(!wide.isError)
        guard case .integer(let returned)? = wide["returned"] else {
            Issue.record("Expected a row count")
            return
        }
        #expect(returned > 100 && returned < 1_000)
        #expect(wide["has_more_rows"] == true)

        let write = await harness.call("database_query", ["path": "Library/default.store", "sql": "DELETE FROM ZORDER"])
        #expect(write.isError && write.text.contains("only reads"))
    }

    // MARK: Push

    @Test func pushSendTakesAnObjectOrText() async {
        let object = await harness.call("push_send", ["payload": ["aps": ["alert": "Hi"]]])
        #expect(object["delivered"] == true)
        let text = await harness.call("push_send", ["payload": #"{"aps":{"badge":3}}"#])
        #expect(text["delivered"] == true)
        #expect(session.pushes == [#"{"aps":{"alert":"Hi"}}"#, #"{"aps":{"badge":3}}"#])
        let invalid = await harness.call("push_send", ["payload": ["alert": "no aps"]])
        #expect(invalid.isError && invalid.text.contains("aps"))
        session.canSendPush = false
        #expect(await harness.call("push_send", ["payload": ["aps": [:]]]).text.contains("Simulator apps only"))
    }

    @Test func pushStatusFallsBackToTheLastReport() async {
        session.lastPushStatus = FakeSession.status(delivered: [
            DeliveredNotification(id: "n1", date: .now, title: "Order ready", subtitle: "", body: "", categoryIdentifier: "",
                                  threadIdentifier: "", userInfoJSON: #"{"orderId":"51"}"#, isRemote: true),
        ])
        session.state = .disconnected(reason: nil)
        let status = await harness.call("push_status", ["session_id": .string(session.id.uuidString)])
        #expect(status["is_live"] == false)
        #expect(status["delivered"]?.array.first?["user_info"] == ["orderId": "51"])
        session.state = .connected
        #expect(await harness.call("push_clear_delivered")["delivered_count"] == 0)
    }

    // MARK: Simulators

    @Test func simulatorToolsLinkAppsToLiveSessions() async {
        inspector.devices = [VirtualDevice(id: "SIM-1", name: "iPhone 17 Pro", system: "iOS 26.1", apps: [
            VirtualDevice.App(id: "coffee.brew", name: "Brew"), VirtualDevice.App(id: "com.other", name: "Other"),
        ])]
        let apps = await harness.call("simulator_apps_list")["simulators"]?.array.first?["apps"]?.array ?? []
        #expect(apps.first?["live_session_id"] == .string(session.id.uuidString))
        #expect(apps.last?["live_session_id"] == .null)

        let relaunch = await harness.call("simulator_relaunch_with_lantern", ["app_id": "coffee.brew"])
        #expect(inspector.relaunched.first?.deviceID == "SIM-1", "the only Simulator is used")
        #expect(relaunch["session"]?["app_id"] == "coffee.brew")
    }
}
