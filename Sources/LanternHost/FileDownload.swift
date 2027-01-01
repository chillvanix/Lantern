//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// A file being saved from the app in chunks. It's written next to its destination under a
/// temporary name and moved into place once whole: a download that fails halfway leaves the file
/// the user chose to replace as it was.
public struct FileDownload: Equatable, Sendable {
    /// The file's path in the app.
    public let path: String
    public let destination: URL
    public private(set) var received: Int64 = 0
    public private(set) var total: Int64 = 0
    private let partial: URL

    public var fraction: Double { total > 0 ? Double(received) / Double(total) : 0 }

    public enum Progress: Equatable, Sendable {
        /// Ask for the chunk at this offset.
        case next(offset: Int64)
        case finished
    }

    /// Starts a download; throws when the destination's folder can't be written to.
    public init(path: String, destination: URL) throws {
        self.path = path
        self.destination = destination
        // On the destination's volume, where moving it into place is a rename.
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        partial = folder.appending(path: destination.lastPathComponent)
        try Data().write(to: partial)
    }

    /// Whether this is the chunk the download waits for.
    public func isExpecting(_ chunk: FileChunk) -> Bool {
        chunk.path == path && chunk.offset == received
    }

    /// Adds the chunk ``isExpecting(_:)`` said yes to.
    public mutating func receive(_ chunk: FileChunk) throws -> Progress {
        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: chunk.data)
        received += Int64(chunk.data.count)
        total = chunk.totalSize
        guard chunk.isLast else {
            // Nothing at an offset inside the file: it's shorter now than when the last chunk was read.
            guard !chunk.data.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            return .next(offset: received)
        }
        _ = try FileManager.default.replaceItemAt(destination, withItemAt: partial)
        discard()
        return .finished
    }

    /// Removes what was downloaded so far.
    public func discard() {
        try? FileManager.default.removeItem(at: partial.deletingLastPathComponent())
    }
}
