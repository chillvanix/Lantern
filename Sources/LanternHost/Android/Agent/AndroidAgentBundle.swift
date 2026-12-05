//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import CryptoKit
import Foundation

/// Lantern's agent for Android apps built without the SDK (docs/android-no-sdk.md), unpacked
/// on this Mac: the bundle `lantern-agent.apk` that `./gradlew :agent:agentBundle` builds, and
/// next to it the native agent for each ABI that was inside it.
///
/// A host pushes both files to the device. adb pushes files, not entries of an archive, so the
/// native agents are unpacked once, here, rather than at every launch.
public struct AndroidAgentBundle: Sendable, Equatable {
    /// The bundle's file name, here and on the device.
    public static let archiveName = "lantern-agent.apk"
    /// The native agent's file name, inside the bundle (`lib/<abi>/`), here and on the device.
    public static let nativeAgentName = "liblantern_agent.so"

    /// The folder holding one unpacked version.
    public let directory: URL
    /// The ABIs the bundle has a native agent for, e.g. `arm64-v8a`, `x86_64`.
    public let abis: Set<String>

    public var archive: URL { directory.appending(path: Self.archiveName) }

    public func nativeAgent(for abi: String) -> URL {
        directory.appending(path: "lib/\(abi)/\(Self.nativeAgentName)")
    }

    public struct Failure: LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// Unpacks `archive` into a folder of `parent` named after a digest of its contents, and
    /// removes every other version there.
    ///
    /// The folder's name makes the version: a newer Lantern ships a different bundle, which
    /// lands in a new folder, while relaunching the same Lantern finds its folder complete and
    /// unpacks nothing. A version is unpacked into a temporary folder and renamed into place
    /// only when complete, so a Lantern that quits half way never leaves a broken version.
    ///
    /// - Parameter runner: Runs `/usr/bin/unzip`, which every Mac has.
    public static func unpack(
        _ archive: URL, into parent: URL, runner: any CommandRunner = ProcessCommandRunner()
    ) async throws -> AndroidAgentBundle {
        let fileManager = FileManager.default
        let version = parent.appending(path: try digest(of: archive))
        if !fileManager.fileExists(atPath: version.path) {
            try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)
            let staging = parent.appending(path: ".unpacking-\(UUID().uuidString)")
            defer { try? fileManager.removeItem(at: staging) }
            try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
            try fileManager.copyItem(at: archive, to: staging.appending(path: archiveName))
            let unzip = try await runner.run(
                URL(filePath: "/usr/bin/unzip"),
                arguments: ["-q", archive.path, "lib/*/\(nativeAgentName)", "-d", staging.path],
                timeout: .seconds(30)
            )
            guard unzip.status == 0 else {
                throw Failure(message: "Couldn't unpack the Android agent: \(unzip.error.isEmpty ? unzip.output : unzip.error)")
            }
            // Another Lantern may have finished the same version first; theirs is as good.
            if !fileManager.fileExists(atPath: version.path) {
                try fileManager.moveItem(at: staging, to: version)
            }
        }
        removeVersions(in: parent, except: version)
        return try AndroidAgentBundle(directory: version)
    }

    /// Reads a folder that ``unpack(_:into:runner:)`` made.
    public init(directory: URL) throws {
        let libraries = directory.appending(path: "lib")
        let abis = (try? FileManager.default.contentsOfDirectory(atPath: libraries.path)) ?? []
        self.directory = directory
        self.abis = Set(abis.filter { abi in
            FileManager.default.fileExists(atPath: libraries.appending(path: "\(abi)/\(Self.nativeAgentName)").path)
        })
        guard !self.abis.isEmpty, FileManager.default.fileExists(atPath: archive.path) else {
            throw Failure(message: "The Android agent at \(directory.path) is incomplete.")
        }
    }

    // MARK: - Versions

    /// A short SHA-256 of the file, read in pieces rather than loaded whole.
    private static func digest(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hash.update(data: chunk)
        }
        // 64 bits tell versions apart; the full digest would only make paths longer.
        return hash.finalize().prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    /// Old versions are only taking space: a device keeps its own copy of the agent, in the
    /// app's `code_cache`, and every launch pushes the current one again.
    private static func removeVersions(in parent: URL, except current: URL) {
        let fileManager = FileManager.default
        let entries = (try? fileManager.contentsOfDirectory(atPath: parent.path)) ?? []
        for entry in entries where entry != current.lastPathComponent && !entry.hasPrefix(".unpacking-") {
            try? fileManager.removeItem(at: parent.appending(path: entry))
        }
    }
}
