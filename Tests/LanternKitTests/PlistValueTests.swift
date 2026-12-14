//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import LanternKit

@Suite("Property-list values")
struct PlistValueTests {
    @Test func keepsBooleansIntegersAndDoublesApart() {
        #expect(PlistValue(foundation: NSNumber(value: true)) == .bool(true))
        #expect(PlistValue(foundation: NSNumber(value: 1)) == .integer(1))
        #expect(PlistValue(foundation: NSNumber(value: 1.5)) == .double(1.5))
    }

    @Test func bridgesNestedContainers() throws {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let foundation: [String: Any] = ["name": "Ivan", "tags": ["a", 2], "nested": ["on": false, "at": date]]
        let value = try #require(PlistValue(foundation: foundation))

        #expect(value == .dictionary([
            "name": .string("Ivan"),
            "tags": .array([.string("a"), .integer(2)]),
            "nested": .dictionary(["on": .bool(false), "at": .date(date)]),
        ]))
        #expect(PlistValue(foundation: value.foundationValue) == value)
    }

    @Test func survivesJSONRoundTrip() throws {
        let value = PlistValue.array([.data(Data([1, 2, 3])), .double(0.25), .dictionary(["k": .bool(true)])])
        let data = try WireCoding.encoder.encode(value)
        #expect(try WireCoding.decoder.decode(PlistValue.self, from: data) == value)
    }

    @Test(arguments: [
        ("42", PlistValue.Kind.integer, PlistValue.integer(42)),
        ("3,5", .double, .double(3.5)),
        ("YES", .bool, .bool(true)),
        ("hello", .string, .string("hello")),
    ])
    func parsesEditorInput(text: String, kind: PlistValue.Kind, expected: PlistValue) {
        #expect(PlistValue.parse(text, as: kind) == expected)
    }

    @Test func rejectsInvalidEditorInput() {
        #expect(PlistValue.parse("forty-two", as: .integer) == nil)
        #expect(PlistValue.parse("maybe", as: .bool) == nil)
    }
}
