//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternMCP

@Suite("Result conventions")
struct OutputTests {
    @Test func wholeTextIsReturnedAsUTF8() {
        let bytes = Output.bytes(Data("café".utf8), limit: 100)

        #expect(bytes["encoding"] == "utf8")
        #expect(bytes["content"] == "café")
        #expect(bytes["returned_bytes"] == 5 && bytes["size"] == 5 && bytes["truncated"] == false)
    }

    /// "café!" is 6 bytes; a 4-byte cut ends inside "é". The text drops the half character,
    /// and `returned_bytes` must count only what the text holds.
    @Test func aCutInsideACharacterCountsOnlyTheBytesReturned() {
        let bytes = Output.bytes(Data("café!".utf8), limit: 4)

        #expect(bytes["encoding"] == "utf8")
        #expect(bytes["content"] == "caf")
        #expect(bytes["returned_bytes"] == 3)
        #expect(bytes["size"] == 6 && bytes["truncated"] == true)
    }

    /// "a€" is 1 + 3 bytes and "a🙂" 1 + 4: every cut inside the last character keeps just "a".
    @Test(arguments: [("a€", 2), ("a€", 3), ("a🙂", 2), ("a🙂", 4)])
    func cutsInsideLongerCharacters(text: String, limit: Int) {
        let bytes = Output.bytes(Data(text.utf8), limit: limit)

        #expect(bytes["encoding"] == "utf8" && bytes["content"] == "a" && bytes["returned_bytes"] == 1)
    }

    @Test func binaryIsReturnedAsBase64() {
        let data = Data([0xFF, 0xFE, 0x00, 0x01])
        let bytes = Output.bytes(data, limit: 3)

        #expect(bytes["encoding"] == "base64")
        #expect(bytes["content"] == .string(data.prefix(3).base64EncodedString()))
        #expect(bytes["returned_bytes"] == 3 && bytes["truncated"] == true)
    }

    @Test func partOfALargerFileReportsTheWholeSize() {
        let bytes = Output.bytes(Data("head".utf8), totalSize: 1_000, limit: 100)

        #expect(bytes["returned_bytes"] == 4 && bytes["size"] == 1_000 && bytes["truncated"] == true)
    }
}
