//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import Lantern
@testable import LanternKit

@Suite("Files plugin")
struct FilesPluginTests {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "LanternTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appending(path: "Documents"), withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: root.appending(path: "Documents/note.txt"))
    }

    @Test func listsDirectoriesFirst() async throws {
        try Data().write(to: root.appending(path: "a.txt"))
        let plugin = FilesPlugin(root: root)
        guard case .listing(let listing) = await plugin.handle(.list(path: "")) else {
            Issue.record("Expected a listing")
            return
        }
        #expect(listing.items.map(\.name) == ["Documents", "a.txt"])
        #expect(listing.items.first?.childCount == 1)
    }

    @Test func readsFilesByRelativePath() async throws {
        let plugin = FilesPlugin(root: root)
        guard case .contents(let contents) = await plugin.handle(.read(path: "Documents/note.txt")) else {
            Issue.record("Expected contents")
            return
        }
        #expect(String(decoding: contents.data, as: UTF8.self) == "hello")
        #expect(contents.path == "Documents/note.txt")
    }

    @Test(arguments: ["..", "../..", "Documents/../../etc", "/etc/passwd"])
    func refusesToEscapeTheSandbox(path: String) async throws {
        let plugin = FilesPlugin(root: root)
        if path.hasPrefix("/") {
            // Absolute paths are appended to the root, so they stay inside it.
            #expect(try await plugin.resolve(path).url.path.hasPrefix(root.resolvingSymlinksInPath().path))
        } else {
            await #expect(throws: FilesError.self) { try await plugin.resolve(path) }
        }
    }

    /// Foundation follows no link of a path that doesn't exist, so this one passed for a file inside.
    @Test func refusesAMissingFileBehindALinkOut() async throws {
        let outside = FileManager.default.temporaryDirectory.appending(path: "LanternOutside-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.appending(path: "link-out"), withDestinationURL: outside)
        let plugin = FilesPlugin(root: root)
        for path in ["link-out", "link-out/missing", "link-out/missing/deeper.txt"] {
            await #expect(throws: (any Error).self) { try await plugin.resolve(path) }
        }
        #expect(try await plugin.resolve("Documents/new.txt").url.lastPathComponent == "new.txt")
    }

    /// The path of a link whose target is gone used to keep a piece of the container's own path.
    @Test func listsADanglingLinkUnderItsOwnPath() async throws {
        try FileManager.default.createSymbolicLink(
            at: root.appending(path: "Documents/gone"), withDestinationURL: root.appending(path: "Documents/missing.txt")
        )
        let plugin = FilesPlugin(root: root)
        guard case .listing(let listing) = await plugin.handle(.list(path: "Documents")) else {
            Issue.record("Expected a listing")
            return
        }
        #expect(listing.items.map(\.path).sorted() == ["Documents/gone", "Documents/note.txt"])
    }

    @Test func deletesAndReturnsTheParentListing() async throws {
        let plugin = FilesPlugin(root: root)
        guard case .listing(let listing) = await plugin.handle(.delete(path: "Documents/note.txt")) else {
            Issue.record("Expected a listing")
            return
        }
        #expect(listing.path == "Documents")
        #expect(listing.items.isEmpty)
    }
}

@Suite("Files plugin — App Groups")
struct FilesPluginGroupTests {
    let sandbox: URL
    let group: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory.appending(path: "LanternGroups-\(UUID().uuidString)")
        sandbox = base.appending(path: "Sandbox")
        group = base.appending(path: "Group")
        try FileManager.default.createDirectory(at: sandbox.appending(path: "Documents"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: group.appending(path: "Library"), withIntermediateDirectories: true)
        try Data("shared".utf8).write(to: group.appending(path: "Library/widget.json"))
    }

    @Test func groupContainersAppearAtTheSandboxRoot() async throws {
        let plugin = FilesPlugin(root: sandbox, groupContainers: ["group.coffee.brew": group])
        guard case .listing(let root) = await plugin.handle(.list(path: "")) else { Issue.record("No listing"); return }
        #expect(root.items.map(\.path).contains("@group.coffee.brew"))

        guard case .listing(let inside) = await plugin.handle(.list(path: "@group.coffee.brew/Library")) else { Issue.record("No listing"); return }
        #expect(inside.items.map(\.path) == ["@group.coffee.brew/Library/widget.json"])

        guard case .contents(let file) = await plugin.handle(.read(path: "@group.coffee.brew/Library/widget.json")) else { Issue.record("No contents"); return }
        #expect(String(decoding: file.data, as: UTF8.self) == "shared")
    }

    @Test(arguments: ["@group.coffee.brew/..", "@group.coffee.brew/../Sandbox", "@group.unknown/x"])
    func groupPathsCannotEscape(path: String) async throws {
        let plugin = FilesPlugin(root: sandbox, groupContainers: ["group.coffee.brew": group])
        await #expect(throws: FilesError.self) { try await plugin.resolve(path) }
    }
}

@Suite("App Group detection")
struct AppGroupDetectionTests {
    @Test func readsGroupsFromEntitlements() throws {
        let entitlements: [String: Any] = [
            "com.apple.security.application-groups": ["group.coffee.brew", "group.*"],
            "application-identifier": "TEAM.coffee.brew",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: entitlements, format: .xml, options: 0)
        #expect(AppGroups.groups(inEntitlements: data) == ["group.coffee.brew"])
        #expect(AppGroups.groups(inEntitlements: nil).isEmpty)
    }
}

@Suite("Files plugin — symlinks")
struct FilesPluginSymlinkTests {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "LanternLinks-\(UUID().uuidString)").resolvingSymlinksInPath()
        let files = FileManager.default
        try files.createDirectory(at: root.appending(path: "Documents/v2"), withIntermediateDirectories: true)
        try Data("keep me".utf8).write(to: root.appending(path: "Documents/v2/data.json"))
        try files.createSymbolicLink(at: root.appending(path: "current"), withDestinationURL: root.appending(path: "Documents/v2"))
        try files.createSymbolicLink(at: root.appending(path: "Documents/up"), withDestinationURL: root)
        try files.createSymbolicLink(at: root.appending(path: "outside"), withDestinationURL: URL(filePath: "/etc"))
    }

    @Test func deletingALinkRemovesTheLinkNotItsTarget() async throws {
        let plugin = FilesPlugin(root: root)
        _ = await plugin.handle(.delete(path: "current"))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "current").path))
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "Documents/v2/data.json").path))
    }

    @Test func aLinkToAnAncestorCannotWipeTheSandbox() async throws {
        let plugin = FilesPlugin(root: root)
        _ = await plugin.handle(.delete(path: "Documents/up"))
        #expect(FileManager.default.fileExists(atPath: root.appending(path: "Documents/v2/data.json").path))
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Documents/up").path))
    }

    @Test func linksAreListedAsThemselves() async throws {
        let plugin = FilesPlugin(root: root)
        guard case .listing(let listing) = await plugin.handle(.list(path: "")) else { Issue.record("No listing"); return }
        let current = try #require(listing.items.first { $0.name == "current" })
        #expect(current.path == "current")
        #expect(current.isSymbolicLink == true)
        #expect(Set(listing.items.map(\.path)).count == listing.items.count) // unique ids
    }

    @Test func linksOutOfTheSandboxCannotBeFollowed() async throws {
        let plugin = FilesPlugin(root: root)
        guard case .failure = await plugin.handle(.list(path: "outside")) else { Issue.record("Listed /etc"); return }
        guard case .failure = await plugin.handle(.read(path: "outside/hosts")) else { Issue.record("Read /etc/hosts"); return }
    }

    @Test func repliesThroughALinkCarryTheRequestedPath() async throws {
        let plugin = FilesPlugin(root: root)
        guard case .contents(let contents) = await plugin.handle(.read(path: "current/data.json")) else { Issue.record("No contents"); return }
        #expect(contents.path == "current/data.json") // not Documents/v2/data.json: the host matches replies by path
        #expect(contents.data == Data("keep me".utf8))
        guard case .chunk(let chunk) = await plugin.handle(.readChunk(path: "current/data.json", offset: 0)) else { Issue.record("No chunk"); return }
        #expect(chunk.path == "current/data.json")
    }
}

@Suite("Files plugin — chunked download")
struct FilesPluginChunkTests {
    @Test func downloadsAFileLargerThanThePreviewLimitInChunks() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "LanternChunks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let original = Data((0..<(10 * 1024 * 1024)).map { UInt8(truncatingIfNeeded: $0 &* 31) })
        try original.write(to: root.appending(path: "big.sqlite"))
        let plugin = FilesPlugin(root: root)

        var assembled = Data()
        var offset: Int64 = 0
        while true {
            guard case .chunk(let chunk) = await plugin.handle(.readChunk(path: "big.sqlite", offset: offset)) else {
                Issue.record("No chunk")
                return
            }
            assembled.append(chunk.data)
            offset += Int64(chunk.data.count)
            if chunk.isLast { break }
        }
        #expect(assembled == original) // all 10 MB, not the 8 MB preview cap
    }
}
