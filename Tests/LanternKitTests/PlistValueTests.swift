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

    /// Regression: a date stored with sub-millisecond digits is read back as text cut to the
    /// millisecond (`.1239` shows as `.123`); writing that back must count as the same date.
    @Test func aDateCutToTheMillisecondIsEquivalent() throws {
        let format = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let stored = Date(timeIntervalSince1970: 1_777_636_800.1239)
        let shown = try format.parse(stored.formatted(format))

        #expect(stored.formatted(format).hasSuffix(".123Z"))
        #expect(PlistValue.date(shown).isEquivalent(to: .date(stored)))
        #expect(!PlistValue.date(stored).isEquivalent(to: .date(stored + 0.0012)))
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
    }

    /// Regression: one "never expires" date in the defaults left the whole tab empty.
    @Test(arguments: [Double.infinity, -.infinity])
    func anInfiniteDateSurvivesTheWire(interval: Double) throws {
        let value = PlistValue.array([.date(Date(timeIntervalSinceReferenceDate: interval)), .integer(1)])
        let received = try WireCoding.decoder.decode(PlistValue.self, from: WireCoding.encoder.encode(value))
        #expect(received.isEquivalent(to: value))
    }

    /// Regression: encoding a value nested a few hundred deep overflowed the app's stack.
    @Test func deepNestingIsCutShort() async throws {
        var foundation: Any = "bottom"
        for _ in 0..<500 { foundation = [foundation] }
        let value = try #require(PlistValue(foundation: foundation))
        let data = try WireCoding.encoder.encode(DefaultsSnapshot(suite: nil, entries: [.init(key: "deep", value: value)], availableSuites: []))
        #expect(String(decoding: data, as: UTF8.self).contains("nested too deep"))
        #expect(try WireCoding.decoder.decode(DefaultsSnapshot.self, from: data).entries.first?.value == value)
    }

    @Test func refusesToDecodeWhatIsNestedTooDeep() {
        let depth = 200
        let json = String(repeating: #"{"type":"array","value":["#, count: depth) + #"{"type":"integer","value":1}"# + String(repeating: "]}", count: depth)
        #expect(throws: DecodingError.self) { try WireCoding.decoder.decode(PlistValue.self, from: Data(json.utf8)) }
    }

    @Test func anUnsignedIntegerOverTheLimitStaysPositive() {
        #expect(PlistValue(foundation: NSNumber(value: UInt64.max)) == .double(Double(UInt64.max)))
        #expect(PlistValue(foundation: NSNumber(value: Int64.min)) == .integer(.min))
    }
}
