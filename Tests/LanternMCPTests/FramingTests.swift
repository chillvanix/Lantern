//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternMCP

@Suite("Line framing and JSON-RPC parsing")
struct FramingTests {
    private func strings(_ lines: [Data]) -> [String] {
        lines.map { String(decoding: $0, as: UTF8.self) }
    }

    @Test func splitsLinesAcrossReads() throws {
        var framer = LineFramer(maximumLength: 1_024)
        #expect(try framer.append(Data(#"{"a":"#.utf8)).isEmpty)
        #expect(strings(try framer.append(Data("1}\n{\"b\":2}\r\n\n{\"c\"".utf8))) == [#"{"a":1}"#, #"{"b":2}"#])
        #expect(strings(try framer.append(Data(":3}\n".utf8))) == [#"{"c":3}"#])
        #expect(framer.finish() == nil)
    }

    @Test func keepsALastLineWithoutNewline() throws {
        var framer = LineFramer(maximumLength: 1_024)
        _ = try framer.append(Data("ping".utf8))
        #expect(framer.finish() == Data("ping".utf8))
    }

    @Test func refusesALineOverTheLimit() throws {
        var framer = LineFramer(maximumLength: 8)
        #expect(strings(try framer.append(Data("12345678\n".utf8))) == ["12345678"], "exactly the limit is fine")
        #expect(throws: LineFramer.LineTooLong.self) { try framer.append(Data("123456789".utf8)) }
    }

    @Test func jsonValueKeepsIntegersDoublesAndBooleansApart() throws {
        let value = try JSONDecoder().decode(JSONValue.self, from: Data(#"{"i":1,"d":1.5,"b":true,"n":null,"s":"x","a":[1]}"#.utf8))
        #expect(value["i"] == .integer(1))
        #expect(value["d"] == .double(1.5))
        #expect(value["b"] == .bool(true))
        #expect(value["n"] == .null)
        #expect(value.jsonString() == #"{"a":[1],"b":true,"d":1.5,"i":1,"n":null,"s":"x"}"#)
    }

    private func parse(_ line: String) throws(JSONRPC.Failure) -> JSONRPC.Incoming? {
        try JSONRPC.Line.parse(Data(line.utf8)).messages.first
    }

    @Test func classifiesMessages() throws {
        guard case .request(.number(3), "ping", nil)? = try parse(#"{"jsonrpc":"2.0","id":3,"method":"ping"}"#) else {
            Issue.record("expected a request")
            return
        }
        guard case .notification("notifications/initialized", _)? = try parse(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#) else {
            Issue.record("expected a notification")
            return
        }
        guard case .response(.string("x"))? = try parse(#"{"jsonrpc":"2.0","id":"x","result":{}}"#) else {
            Issue.record("expected a response")
            return
        }
        guard case .response(nil)? = try parse(#"{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"?"}}"#) else {
            Issue.record("a response with a null id is still a response")
            return
        }
        #expect(throws: JSONRPC.Failure.self) { try parse(#"{"jsonrpc":"2.0","id":1}"#) }
        #expect(throws: JSONRPC.Failure.self) { try parse(#"{"jsonrpc":"2.0","id":null,"method":"ping"}"#) }
    }

    @Test func aBatchKeepsItsElementsApart() throws {
        let line = try JSONRPC.Line.parse(Data(#"[{"jsonrpc":"2.0","id":1,"method":"ping"},42,{"jsonrpc":"2.0","method":"x"}]"#.utf8))
        guard case .batch(let results) = line else {
            Issue.record("expected a batch")
            return
        }
        #expect(results.count == 3)
        #expect(line.messages.count == 2, "the element that isn't a message is left out")
        #expect(throws: JSONRPC.Failure.self) { try JSONRPC.Line.parse(Data("[]".utf8)) }
    }

    /// The bridge answers what the app never did when it quits; a request the client
    /// cancelled must not be among them.
    @Test func theBridgeForgetsCancelledAndAnsweredRequests() {
        var unanswered = UnansweredRequests()
        unanswered.clientSent(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call"}"#.utf8))
        unanswered.clientSent(Data(#"{"jsonrpc":"2.0","id":"two","method":"tools/call"}"#.utf8))
        unanswered.clientSent(Data(#"{"jsonrpc":"2.0","id":3,"method":"tools/call"}"#.utf8))
        unanswered.clientSent(Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))

        unanswered.appSent(Data(#"{"jsonrpc":"2.0","id":1,"result":{}}"#.utf8))
        unanswered.clientSent(Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"two"}}"#.utf8))

        #expect(unanswered.removeAll() == [.number(3)])
        #expect(unanswered.ids.isEmpty)
    }

    /// The bridge relays batches unchanged; it counts the requests inside them.
    @Test func theBridgeCountsRequestsInBatches() {
        var unanswered = UnansweredRequests()
        unanswered.clientSent(Data(#"[{"jsonrpc":"2.0","id":1,"method":"ping"},{"jsonrpc":"2.0","id":2,"method":"tools/call"}]"#.utf8))
        #expect(unanswered.ids == [.number(1), .number(2)])
        unanswered.appSent(Data(#"[{"jsonrpc":"2.0","id":2,"result":{}},{"jsonrpc":"2.0","id":1,"result":{}}]"#.utf8))
        #expect(unanswered.ids.isEmpty)
    }
}
