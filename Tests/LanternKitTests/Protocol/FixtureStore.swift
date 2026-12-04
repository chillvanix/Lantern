//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Where the protocol fixtures live, and how they are recorded.
///
///     LANTERN_RECORD_FIXTURES=1 swift test --filter ProtocolFixture
///
/// rewrites every fixture from ``ProtocolSamples`` before the tests check against them.
enum FixtureStore {
    /// `Tests/Fixtures/protocol`, found from this file's location: fixtures are shared with
    /// other implementations, so they sit outside any one test target.
    static let directory = URL(filePath: #filePath)
        .deletingLastPathComponent() // Protocol
        .deletingLastPathComponent() // LanternKitTests
        .deletingLastPathComponent() // Tests
        .appending(path: "Fixtures/protocol", directoryHint: .isDirectory)

    static let framesDirectory = directory.appending(path: "frames", directoryHint: .isDirectory)
    static let invalidFramesDirectory = framesDirectory.appending(path: "invalid", directoryHint: .isDirectory)

    /// Indented and sorted, so a change to a model shows up as a readable diff.
    static let fixtureEncoder = WireCoding.makeEncoder(formatting: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    /// Compact and sorted: the bytes inside a framed sample, the same on every run.
    static let frameEncoder = WireCoding.makeEncoder(formatting: [.sortedKeys])

    static func jsonURL(for sample: ProtocolSample) -> URL {
        directory.appending(path: sample.name + ".json")
    }

    static func frameURL(for sample: ProtocolSample) -> URL {
        framesDirectory.appending(path: sample.name + ".bin")
    }

    static func invalidFrameURL(for frame: InvalidFrame) -> URL {
        invalidFramesDirectory.appending(path: frame.name + ".bin")
    }

    /// The envelope a framed sample holds: the sample's plugin and its compact, sorted JSON.
    static func envelope(for sample: ProtocolSample) throws -> Envelope {
        Envelope(plugin: sample.plugin, body: try sample.encode(frameEncoder))
    }

    /// Names of the files with `extension` directly inside `directory`, without the extension.
    static func names(in directory: URL, extension: String) throws -> Set<String> {
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        return Set(files.filter { $0.hasSuffix("." + `extension`) }.map { String($0.dropLast(`extension`.count + 1)) })
    }

    // MARK: - Recording

    /// Call first in every fixture test. Tests run in parallel, so recording happens once,
    /// in a static initialiser (which Swift runs exactly once), before any test reads.
    static func prepare() throws {
        try recording.get()
    }

    private static let recording = Result<Void, any Error> {
        guard ProcessInfo.processInfo.environment["LANTERN_RECORD_FIXTURES"] == "1" else { return }
        try recordAll()
    }

    private static func recordAll() throws {
        // Start clean, so a renamed or removed sample leaves no stale file behind.
        try? FileManager.default.removeItem(at: directory)
        for sample in ProtocolSamples.all {
            try write(try sample.encode(fixtureEncoder) + Data("\n".utf8), to: jsonURL(for: sample))
            if ProtocolSamples.framed.contains(sample.name) {
                try write(WireFrame.encode(try envelope(for: sample)), to: frameURL(for: sample))
            }
        }
        for frame in ProtocolSamples.invalidFrames {
            try write(Data(frame.bytes), to: invalidFrameURL(for: frame))
        }
        try write(Data(readme.utf8), to: directory.appending(path: "README.md"))
    }

    private static func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// Recorded with the fixtures, so the folder explains itself wherever it is copied.
    private static let readme = """
        # Lantern protocol fixtures

        Golden samples of every Lantern wire message, recorded from the Swift models. They are
        the contract for every implementation of the protocol: docs/protocol.md says what the
        messages mean; these files say exactly what they look like.

        Generated files: don't edit by hand. To re-record after a deliberate change:

            LANTERN_RECORD_FIXTURES=1 swift test --filter ProtocolFixture

        then review the diff — every changed line is a change other implementations must make.

        ## Layout

        - `<plugin>.<host|device>.<case>[.<variant>].json` — one message body. `host` messages
          go from the Mac or Windows app to the inspected app, `device` messages the other way.
          `<case>` is the message's single top-level key. Sorted keys and indentation are only
          for reading; on the wire key order and whitespace are free.
        - `frames/<name>.bin` — the same message as a complete frame: 4-byte big-endian length,
          1-byte plugin id length, plugin id, then the body as compact JSON with sorted keys.
        - `frames/invalid/*.bin` — frames a receiver must reject (and close the connection):
          zero length, over the 64 MiB frame limit, over the 1 MiB limit for host messages,
          a plugin id longer than the payload, a plugin id that isn't UTF-8.

        ## Passing

        An implementation passes when, for every `.json` file:

        1. decoding it into its message type succeeds, and encoding the result again gives a
           document *semantically* equal to the file — same keys, same types (`true` is not
           `1`), same values, integers compared exactly (`9007199254740993` must survive);
        2. encoding the model built from the same values gives that document too;

        and every `frames/*.bin` decodes to its `.json` twin, and re-encoding that envelope
        with the same body bytes reproduces the `.bin` file byte for byte.

        """
}

/// Bytes a receiver must refuse, with what Swift's ``WireFrame`` says about them.
struct InvalidFrame: Sendable {
    let name: String
    let bytes: [UInt8]
    /// The receiver's limit: `maximumHostMessageLength` for an app reading host frames.
    let maximum: Int
    let error: WireFrame.Error
}
