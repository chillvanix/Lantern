//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing

/// The fixtures are only as strict as the equality they are checked with.
@Suite("Semantic JSON equality")
struct JSONValueTests {
    private func json(_ text: String) throws -> JSONValue {
        try JSONValue(parsing: Data(text.utf8))
    }

    @Test func ignoresKeyOrderWhitespaceAndSlashEscaping() throws {
        #expect(try json(#"{"a":1,"b":"x/y"}"#) == json(#"{ "b" : "x\/y",  "a" : 1 }"#))
    }

    @Test func aBooleanIsNotANumber() throws {
        #expect(try json("true") != json("1"))
        #expect(try json("false") != json("0"))
    }

    @Test func integersAreComparedExactly() throws {
        // 2⁵³ + 1 and 2⁵³ are the same Double; as JSON integers they must differ.
        #expect(try json("9007199254740993") != json("9007199254740992"))
        #expect(try json("9223372036854775807") == json("9223372036854775807"))
    }

    @Test func anIntegerEqualsTheSameDecimal() throws {
        #expect(try json("3") == json("3.0"))
        #expect(try json("0.1") != json("0.10000000149011612"))
    }

    @Test func nullIsNotAMissingKey() throws {
        #expect(try json(#"{"a":null}"#) != json("{}"))
    }

    @Test func reportsWhereDocumentsDiffer() throws {
        let difference = try json(#"{"a":{"b":[1,2]}}"#).firstDifference(from: json(#"{"a":{"b":[1,3]}}"#))
        #expect(difference == "$.a.b[1]: 2 ≠ 3")
    }
}
