//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternKit

/// Fields added within a protocol version must be optional, so an app and a host one
/// patch release apart still understand each other.
@Suite("HTTPTransaction coding")
struct TransactionCodingTests {
    /// What an SDK from before `redirectedTo` sends.
    private let olderTransaction = #"""
    {"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","startDate":0,"url":"https://example.com/a","method":"GET",
     "requestHeaders":[],"state":"completed","statusCode":302,"responseHeaders":[]}
    """#

    @Test func aNewerHostReadsAnOlderSDK() throws {
        let decoded = try WireCoding.decoder.decode(HTTPTransaction.self, from: Data(olderTransaction.utf8))
        #expect(decoded.statusCode == 302)
        #expect(decoded.redirectedTo == nil)
        #expect(decoded.mockRuleID == nil)
    }

    @Test func anOlderHostReadsANewerSDK() throws {
        /// The shape of `HTTPTransaction` before `redirectedTo`, as an older host decodes it.
        struct OlderShape: Decodable { let url: String; let state: String; let statusCode: Int? }
        let current = HTTPTransaction(url: "https://example.com/a", method: "GET", state: .completed, statusCode: 307, redirectedTo: "https://example.com/b")
        let decoded = try WireCoding.decoder.decode(OlderShape.self, from: WireCoding.encoder.encode(current))
        #expect(decoded.statusCode == 307 && decoded.state == "completed")
    }
}
