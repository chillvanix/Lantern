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

    /// The regression behind `defaults_set` timing out on dates with fractional seconds.
    @Test func dateWithMillisecondsIsEquivalentAfterJSONRoundTrip() throws {
        let sent = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-05-01T12:00:00.123Z")
        let value = PlistValue.dictionary(["at": .array([.date(sent)])])
        let received = try WireCoding.decoder.decode(PlistValue.self, from: WireCoding.encoder.encode(value))

        #expect(received != value, "the wire shifts the date; if this starts passing, isEquivalent may be unneeded")
        #expect(received.isEquivalent(to: value))
    }

    @Test func equivalenceStillTellsValuesApart() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(!PlistValue.date(date).isEquivalent(to: .date(date + 0.002)))
        #expect(!PlistValue.integer(1).isEquivalent(to: .double(1)))
        #expect(!PlistValue.array([.bool(true)]).isEquivalent(to: .array([.bool(true), .bool(true)])))
        #expect(!PlistValue.dictionary(["a": .string("x")]).isEquivalent(to: .dictionary(["b": .string("x")])))
        #expect(PlistValue.double(.nan).isEquivalent(to: .double(.nan)))
    }

    @Test func snapshotContainsAnEquivalentEntry() {
        let date = Date(timeIntervalSince1970: 1_800_000_000.123_2)
        let snapshot = DefaultsSnapshot(suite: nil, entries: [DefaultsEntry(key: "at", value: .date(date))], availableSuites: [])
        #expect(snapshot.contains("at", equivalentTo: .date(date + 0.000_1)))
        #expect(!snapshot.contains("other", equivalentTo: .date(date)))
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
        #expect(PlistValue.Kind.creatable(on: .android).contains(.long))
        #expect(!PlistValue.Kind.creatable(on: .android).contains(.date))
        #expect(PlistValue.Kind.creatable(on: .iOS) == [.string, .integer, .double, .bool, .date])
        // An app too old to say which platform it runs on is an Apple one.
        #expect(PlistValue.Kind.creatable(on: nil) == PlistValue.Kind.creatable(on: .iOS))
    }
}
