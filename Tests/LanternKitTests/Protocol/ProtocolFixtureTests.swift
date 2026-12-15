//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import Testing

/// The Swift models against the golden fixtures in Tests/Fixtures/protocol: the contract
/// every implementation of the protocol is held to.
/// See ``FixtureStore`` for how to re-record them.
@Suite("Protocol fixtures")
struct ProtocolFixtureTests {
    // MARK: - Messages

    @Test("Encoding matches the fixture", arguments: ProtocolSamples.all)
    func encodingMatchesFixture(_ sample: ProtocolSample) throws {
        try FixtureStore.prepare()
        let fixture = try JSONValue(parsing: Data(contentsOf: FixtureStore.jsonURL(for: sample)))
        let encoded = try JSONValue(parsing: sample.encode(WireCoding.encoder))
        let difference = encoded.firstDifference(from: fixture)
        #expect(difference == nil, "\(sample.name): \(difference ?? "")")
    }

    @Test("Decoding the fixture loses nothing", arguments: ProtocolSamples.all)
    func decodingIsLossless(_ sample: ProtocolSample) throws {
        try FixtureStore.prepare()
        let data = try Data(contentsOf: FixtureStore.jsonURL(for: sample))
        let fixture = try JSONValue(parsing: data)
        let roundTripped = try JSONValue(parsing: sample.reencode(data))
        let difference = roundTripped.firstDifference(from: fixture)
        #expect(difference == nil, "\(sample.name): \(difference ?? "")")
    }

    @Test func everyFixtureFileHasASample() throws {
        try FixtureStore.prepare()
        let files = try FixtureStore.names(in: FixtureStore.directory, extension: "json")
        let samples = Set(ProtocolSamples.all.map(\.name))
        #expect(files.subtracting(samples).isEmpty, "Stale fixtures: \(files.subtracting(samples).sorted())")
        #expect(samples.subtracting(files).isEmpty, "Missing fixtures: \(samples.subtracting(files).sorted())")
    }

    @Test func sampleNamesAreUnique() {
        let names = ProtocolSamples.all.map(\.name)
        #expect(names.count == Set(names).count)
    }

    /// Every case of every channel, by direction. Swift can't list an enum's cases with
    /// associated values, so this list is kept by hand: add a case here with its sample.
    static let expectedCases: [String: Set<String>] = [
        "app.host": ["hello"],
        "app.device": ["hello", "incompatible"],
        "defaults.host": ["fetch", "set", "remove"],
        "defaults.device": ["snapshot"],
        "network.host": ["clear", "setMocks"],
        "network.device": ["history", "update", "cleared"],
        "logs.host": ["clear"],
        "logs.device": ["history", "append", "cleared"],
        "files.host": ["list", "read", "readChunk", "delete"],
        "files.device": ["listing", "contents", "chunk", "failure"],
        "push.host": ["refresh", "clearDelivered"],
        "push.device": ["status"],
        "database.host": ["list", "schema", "query", "watch"],
        "database.device": ["databases", "schema", "result", "changed", "failure"],
    ]

    @Test func everyMessageCaseHasASample() {
        let covered = Dictionary(grouping: ProtocolSamples.all) { "\($0.plugin.rawValue).\($0.direction.rawValue)" }
            .mapValues { Set($0.map(\.caseName)) }
        #expect(covered == Self.expectedCases)
    }

    @Test func everyValueKindHasAFixture() throws {
        try FixtureStore.prepare()
        var kinds = Set<String>()
        for sample in ProtocolSamples.all where sample.plugin == .defaults {
            collectValueKinds(in: try JSONValue(parsing: Data(contentsOf: FixtureStore.jsonURL(for: sample))), into: &kinds)
        }
        #expect(kinds == Set(PlistValue.Kind.allCases.map(\.rawValue)))
    }

    /// A `PlistValue` is an object with exactly the keys `type` and `value`.
    private func collectValueKinds(in json: JSONValue, into kinds: inout Set<String>) {
        switch json {
        case .object(let object):
            if object.count == 2, case .string(let type)? = object["type"], object["value"] != nil {
                kinds.insert(type)
            }
            object.values.forEach { collectValueKinds(in: $0, into: &kinds) }
        case .array(let values):
            values.forEach { collectValueKinds(in: $0, into: &kinds) }
        default:
            break
        }
    }

    // MARK: - Frames

    static let framedSamples = ProtocolSamples.all.filter { ProtocolSamples.framed.contains($0.name) }

    @Test("A framed sample has the exact bytes", arguments: framedSamples)
    func frameMatchesFixture(_ sample: ProtocolSample) throws {
        try FixtureStore.prepare()
        let expected = WireFrame.encode(try FixtureStore.envelope(for: sample))
        #expect(try Data(contentsOf: FixtureStore.frameURL(for: sample)) == expected)
    }

    @Test("A framed sample decodes to its message", arguments: framedSamples)
    func frameDecodes(_ sample: ProtocolSample) throws {
        try FixtureStore.prepare()
        let envelope = try Self.decodeFrame(Data(contentsOf: FixtureStore.frameURL(for: sample)))
        #expect(envelope.plugin == sample.plugin)
        let fixture = try JSONValue(parsing: Data(contentsOf: FixtureStore.jsonURL(for: sample)))
        #expect(try JSONValue(parsing: envelope.body) == fixture)
    }

    @Test func everyFrameFileHasASample() throws {
        try FixtureStore.prepare()
        #expect(try FixtureStore.names(in: FixtureStore.framesDirectory, extension: "bin") == ProtocolSamples.framed)
        let invalid = try FixtureStore.names(in: FixtureStore.invalidFramesDirectory, extension: "bin")
        #expect(invalid == Set(ProtocolSamples.invalidFrames.map(\.name)))
    }

    @Test("An invalid frame is rejected", arguments: ProtocolSamples.invalidFrames.map(\.name))
    func invalidFrameIsRejected(_ name: String) throws {
        try FixtureStore.prepare()
        let frame = try #require(ProtocolSamples.invalidFrames.first { $0.name == name })
        let bytes = try Data(contentsOf: FixtureStore.invalidFrameURL(for: frame))
        #expect(bytes == Data(frame.bytes))
        #expect(throws: frame.error) { try Self.decodeFrame(bytes, maximum: frame.maximum) }
    }

    /// Reads one whole frame the way a connection does: header, limit check, payload.
    static func decodeFrame(_ frame: Data, maximum: Int = WireFrame.maximumLength) throws -> Envelope {
        let length = try WireFrame.payloadLength(header: Data(frame.prefix(WireFrame.headerSize)), maximum: maximum)
        guard frame.count == WireFrame.headerSize + length else { throw WireFrame.Error.malformed }
        return try WireFrame.decode(payload: Data(frame.dropFirst(WireFrame.headerSize)))
    }
}
