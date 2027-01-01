//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Testing

@Suite("JSON for reading")
struct JSONTextTests {
    private func text(_ json: String) -> String? { JSONText(Data(json.utf8))?.text }

    @Test func keepsOrderAndNumbersAsWritten() {
        #expect(text(#"{"b":12345678901234567890,"a":[0.10,1e2],"c":{}}"#) == """
            {
              "b": 12345678901234567890,
              "a": [
                0.10,
                1e2
              ],
              "c": {}
            }
            """)
    }

    @Test func runsMarkEveryToken() throws {
        let json = try #require(JSONText(Data(#"{"ключ 😀":"кава","n":-1,"ok":true}"#.utf8)))
        let pieces = json.runs.map { ((json.text as NSString).substring(with: $0.range), $0.token) }
        #expect(pieces.contains { $0 == ("\"ключ 😀\"", .key) })
        #expect(pieces.contains { $0 == ("\"кава\"", .string) })
        #expect(pieces.contains { $0 == ("-1", .number) })
        #expect(pieces.contains { $0 == ("true", .keyword) })
    }

    @Test func linesOfJSONStayLines() {
        #expect(text("{}\n[]\n\"a\"") == "{}\n[]\n\"a\"")
    }

    @Test(arguments: [#"{"a":"unfinis"#, #"{"a":tru"#, #"[1,2"#, #"{"a":{"b":"#, #"["\"#])
    func cutOffJSONStillReads(_ json: String) {
        #expect(text(json) != nil)
    }

    /// Labelled JSON by the server, but laid out as JSON it would lose its spaces.
    @Test(arguments: ["[ERROR] no such user", "{ not json }", "Service unavailable", "<html></html>", "1, 2", "}", "", "tru than"])
    func otherTextIsLeftAlone(_ text: String) {
        #expect(JSONText(Data(text.utf8)) == nil)
        #expect(JSONText.formatted(text) == text)
    }

    @Test func aByteOrderMarkIsNoPartOfTheText() {
        let data = Data([0xEF, 0xBB, 0xBF]) + Data("[1]".utf8)
        #expect(JSONText.isDocument(data))
        #expect(JSONText(data)?.text == "[\n  1\n]")
    }

    /// Without the comma, `1 2` would be shown as a number the app never sent.
    @Test(arguments: ["[1 2]", "[1,,2]", #"["a" "b"]"#, #"{"a" 1}"#, #"{"a":1 "b":2}"#, #"{"a":1:2}"#, "[{} {}]"])
    func missingPunctuationIsNotGuessed(_ json: String) {
        #expect(text(json) == nil)
    }

    @Test func aCutInsideACharacterIsNotBinary() {
        let text = Data(String(repeating: "кава ", count: 2_000).utf8)
        for length in 4_090...4_099 {
            #expect(text.prefix(length).looksLikeText(isCutOff: true))
            #expect(HTTPBody(data: text.prefix(length), totalSize: text.count, contentType: nil).text != nil)
        }
        #expect(text.looksLikeText())
        #expect(!Data([0xFF, 0xD8, 0xFF, 0xE0]).looksLikeText())
        #expect(!Data([0x01, 0xFF]).looksLikeText(), "A short value is whole: its last byte isn't a cut character")
        #expect(Data([0xD0]).utf8Text() == nil)
    }
}
