//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// Browses the app's sandbox and its App Group containers.
///
/// Paths on the wire are relative: `""` is the sandbox, `"Documents/a.json"` is inside it,
/// and `"@group.com.app/Library/x"` is inside that App Group's shared container (the group
/// containers appear as folders at the sandbox root). Every path is resolved defensively:
/// nothing outside its root can be listed, read or deleted.
actor FilesPlugin: DevicePlugin {
    nonisolated let id = PluginID.files
    static let maximumReadSize: Int64 = 8 * 1024 * 1024

    typealias Root = SandboxRoots.Root

    private let roots: SandboxRoots
    private var hub: Hub?

    /// What "the sandbox" means for this process. For a sandboxed app that's its container;
    /// a non-sandboxed Mac app has no container, and its home folder is the user's whole
    /// home — so it gets only its own Application Support folder.
    static var defaultRoot: URL {
        #if os(macOS) || targetEnvironment(macCatalyst)
        if !hasContainer {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            return support.appending(path: Bundle.main.bundleIdentifier ?? ProcessInfo.processInfo.processName, directoryHint: .isDirectory)
        }
        #endif
        return URL(filePath: NSHomeDirectory(), directoryHint: .isDirectory)
    }

    /// Whether the home folder is the app's own container, which it isn't for a Mac app without
    /// the sandbox.
    static var hasContainer: Bool {
        #if os(macOS) || targetEnvironment(macCatalyst)
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
        #else
        true
        #endif
    }

    init(root: URL = FilesPlugin.defaultRoot, groupContainers: [String: URL] = [:]) {
        roots = SandboxRoots(sandbox: root, groupContainers: groupContainers)
    }

    func activate(_ hub: Hub) { self.hub = hub }
    func deactivate() { hub = nil }

    func peerDidConnect(_ peer: PeerID) async {
        await reply(.list(path: ""), to: peer)
    }

    func receive(_ envelope: Envelope, from peer: PeerID) async {
        guard let message = try? envelope.hostMessage(of: FilesChannel.self) else { return }
        await reply(message, to: peer)
    }

    private func reply(_ message: FilesChannel.HostMessage, to peer: PeerID) async {
        await hub?.send(FilesChannel.self, handle(message), to: peer)
    }

    func handle(_ message: FilesChannel.HostMessage) -> FilesChannel.DeviceMessage {
        do {
            switch message {
            case .list(let path):
                return .listing(try list(path))
            case .read(let path):
                return .contents(try read(path))
            case .readChunk(let path, let offset):
                return .chunk(try readChunk(path, offset: offset))
            case .delete(let path):
                // Don't follow a final symlink: deleting a link must remove the link itself.
                let (url, root) = try resolve(path, followingFinalLink: false)
                guard url.path != root.url.path else { throw FilesError.outsideSandbox }
                try FileManager.default.removeItem(at: url)
                return .listing(try list(parent(of: path)))
            }
        } catch {
            let path = switch message {
            case .list(let path), .read(let path), .readChunk(let path, _), .delete(let path): path
            }
            return .failure(path: path, message: error.localizedDescription)
        }
    }

    // MARK: - File system

    private static let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]

    private func list(_ path: String) throws -> DirectoryListing {
        let (directory, root) = try resolve(path)
        let urls = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: Self.keys)
        var items = urls.map { item(at: $0, in: root) }
        if path.isEmpty {
            // App Group containers show up as folders at the top of the sandbox.
            items += roots.groups.map { group in
                FileItem(
                    name: group.prefix, path: group.prefix, isDirectory: true, size: 0,
                    modified: try? group.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                    childCount: (try? FileManager.default.contentsOfDirectory(atPath: group.url.path).count) ?? 0
                )
            }
        }
        items.sort { lhs, rhs in
            lhs.isDirectory != rhs.isDirectory ? lhs.isDirectory : lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
        return DirectoryListing(path: path, items: items)
    }

    private func item(at url: URL, in root: Root) -> FileItem {
        let values = try? url.resourceValues(forKeys: Set(Self.keys))
        let isLink = values?.isSymbolicLink ?? false
        let isDirectory = !isLink && (values?.isDirectory ?? false)
        return FileItem(
            name: url.lastPathComponent,
            path: relativePath(of: url, in: root),
            isDirectory: isDirectory,
            size: Int64(values?.fileSize ?? 0),
            modified: values?.contentModificationDate,
            childCount: isDirectory ? (try? FileManager.default.contentsOfDirectory(atPath: url.path).count) : nil,
            isSymbolicLink: isLink ? true : nil
        )
    }

    private func read(_ path: String) throws -> FileContents {
        let url = try resolve(path).url
        let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: Int(Self.maximumReadSize)) ?? Data()
        // The requested path, not the resolved one: through a symlink they differ, and the
        // host matches the reply to its request by path.
        return FileContents(path: path, data: data, totalSize: max(size, Int64(data.count)))
    }

    private func readChunk(_ path: String, offset: Int64) throws -> FileChunk {
        let url = try resolve(path).url
        let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(max(offset, 0)))
        let data = try handle.read(upToCount: FileChunk.maximumSize) ?? Data()
        return FileChunk(path: path, offset: offset, data: data, totalSize: max(size, offset + Int64(data.count)))
    }

    /// Maps a wire path to a URL inside its root (see ``SandboxRoots/resolve(_:followingFinalLink:)``).
    func resolve(_ path: String, followingFinalLink: Bool = true) throws -> (url: URL, root: Root) {
        try roots.resolve(path, followingFinalLink: followingFinalLink)
    }

    private func relativePath(of url: URL, in root: Root) -> String {
        roots.relativePath(of: url, in: root)
    }

    private func parent(of path: String) -> String {
        path.split(separator: "/").dropLast().joined(separator: "/")
    }
}

/// Shared with the database plugin, which resolves paths the same way.
typealias FilesError = SandboxPathError
