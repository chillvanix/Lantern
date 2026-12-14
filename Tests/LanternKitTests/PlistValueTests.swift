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
        #expect(PlistValue.parse("9223372036854775808", as: .long) == nil)
    }

    // MARK: - Android kinds

    @Test(arguments: [
        ("9007199254740993", PlistValue.Kind.long, PlistValue.long(9_007_199_254_740_993)),
        ("0,75", .float, .float(0.75)),
        ("oat milk\ndecaf\n\ndecaf", .stringSet, .stringSet(["decaf", "oat milk"])),
    ])
    func parsesAndroidEditorInput(text: String, kind: PlistValue.Kind, expected: PlistValue) {
        #expect(PlistValue.parse(text, as: kind) == expected)
    }

    @Test func limitsAndroidIntegersToJavaInt() {
        #expect(PlistValue.parse("2147483647", as: .integer, on: .android) == .integer(2_147_483_647))
        #expect(PlistValue.parse("-2147483648", as: .integer, on: .android) == .integer(-2_147_483_648))
        #expect(PlistValue.parse("2147483648", as: .integer, on: .android) == nil)
        #expect(PlistValue.parse("5000000000", as: .integer, on: .android) == nil)
        // Apple's `Int` is 64-bit, so the same number is fine there.
        #expect(PlistValue.parse("5000000000", as: .integer, on: .iOS) == .integer(5_000_000_000))
    }

    @Test func offersDoubleOnlyWhereAndroidCanStoreIt() {
        #expect(!PlistValue.Kind.creatable(on: .android, suite: nil).contains(.double))
        #expect(!PlistValue.Kind.creatable(on: .android, suite: "prefs").contains(.double))
        #expect(PlistValue.Kind.creatable(on: .android, suite: "datastore/settings").contains(.double))
        #expect(PlistValue.Kind.creatable(on: .iOS, suite: nil) == [.string, .integer, .double, .bool, .date])
    }

    @Test func knowsWhichStringSetsLineEditingWouldDamage() {
        #expect(PlistValue.isEditableAsLines(["decaf", "oat milk"]))
        #expect(!PlistValue.isEditableAsLines(["", "decaf"]))
        #expect(!PlistValue.isEditableAsLines(["two\nlines"]))
    }

    @Test func keepsLongAndFloatDistinctFromIntegerAndDouble() throws {
        // The kind travels with the value, so an Android `Long` never comes back as an `Int`.
        let values: [PlistValue] = [.integer(7), .long(7), .double(0.5), .float(0.5)]
        let decoded = try WireCoding.decoder.decode([PlistValue].self, from: WireCoding.encoder.encode(values))
        #expect(decoded == values)
        #expect(decoded.map(\.kind) == [.integer, .long, .double, .float])
    }

    @Test func showsAStringSetAsSortedChildren() {
        let value = PlistValue.stringSet(["b", "a"])
        #expect(value.isContainer)
        #expect(value.children.map(\.value) == [.string("a"), .string("b")])
        #expect(value.summary == "2 strings")
    }

    @Test func offersOnlyKindsThePlatformCanStore() {
        #expect(PlistValue.Kind.creatable(on: .android, suite: nil).contains(.long))
        #expect(!PlistValue.Kind.creatable(on: .android, suite: nil).contains(.date))
        // An app too old to say which platform it runs on is an Apple one.
        #expect(PlistValue.Kind.creatable(on: nil, suite: nil) == PlistValue.Kind.creatable(on: .iOS, suite: nil))
    }
}
