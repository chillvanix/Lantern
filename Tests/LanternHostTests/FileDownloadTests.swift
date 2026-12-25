//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Testing

@Suite("Saving a file from the app")
struct FileDownloadTests {
    private let destination = FileManager.default.temporaryDirectory.appending(path: "LanternDownload-\(UUID().uuidString).txt")

    private func chunk(_ text: String, at offset: Int64, of total: Int64) -> FileChunk {
        FileChunk(path: "a.txt", offset: offset, data: Data(text.utf8), totalSize: total)
    }

    @Test func replacesTheFileOnlyOnceWhole() throws {
        defer { try? FileManager.default.removeItem(at: destination) }
        try "old".write(to: destination, atomically: true, encoding: .utf8)
        var download = try FileDownload(path: "a.txt", destination: destination)
        #expect(try download.receive(chunk("hello ", at: 0, of: 11)) == .next(offset: 6))
        #expect(try String(contentsOf: destination, encoding: .utf8) == "old")
        #expect(!download.isExpecting(chunk("hello ", at: 0, of: 11)), "an agent's chunk of the same file")
        #expect(try download.receive(chunk("world", at: 6, of: 11)) == .finished)
        #expect(try String(contentsOf: destination, encoding: .utf8) == "hello world")
    }

    @Test func aFailedDownloadLeavesTheOldFile() throws {
        defer { try? FileManager.default.removeItem(at: destination) }
        try "old".write(to: destination, atomically: true, encoding: .utf8)
        var download = try FileDownload(path: "a.txt", destination: destination)
        _ = try download.receive(chunk("hal", at: 0, of: 6))
        download.discard()
        #expect(try String(contentsOf: destination, encoding: .utf8) == "old")
    }

    @Test func aFileThatShrankIsAnError() throws {
        var download = try FileDownload(path: "a.txt", destination: destination)
        _ = try download.receive(chunk("hal", at: 0, of: 6))
        #expect(throws: (any Error).self) { try download.receive(chunk("", at: 3, of: 6)) }
        download.discard()
    }

    @Test func anEmptyFileIsAFile() throws {
        defer { try? FileManager.default.removeItem(at: destination) }
        var download = try FileDownload(path: "a.txt", destination: destination)
        #expect(try download.receive(chunk("", at: 0, of: 0)) == .finished)
        #expect(FileManager.default.fileExists(atPath: destination.path))
    }
}
