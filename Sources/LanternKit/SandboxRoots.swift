//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// The folders an inspected app owns, and the mapping between them and wire paths.
///
/// Wire paths are relative: `""` is the sandbox, `"Documents/a.json"` is inside it, and
/// `"@group.com.app/Library/x"` is inside that App Group's shared container. Every path is
/// resolved defensively: nothing outside its root can be reached through `..` or a symlink.
///
/// The SDK resolves paths with it inside the app; the Mac resolves them with it on a
/// Simulator app's container, which lies on the Mac's own disk.
public struct SandboxRoots: Sendable {
    public struct Root: Sendable {
        /// `""` for the sandbox, `"@<group id>"` for an App Group container.
        public let prefix: String
        public let url: URL
    }

    public let sandbox: Root
    /// App Group containers, by prefix.
    public let groups: [Root]

    public init(sandbox: URL, groupContainers: [String: URL] = [:]) {
        self.sandbox = Root(prefix: "", url: Self.resolvingLinks(sandbox.standardizedFileURL))
        groups = groupContainers
            .map { Root(prefix: "@" + $0.key, url: Self.resolvingLinks($0.value.standardizedFileURL)) }
            .sorted { $0.prefix < $1.prefix }
    }

    /// The sandbox first, then the App Groups.
    public var all: [Root] { [sandbox] + groups }

    /// Maps a wire path to a URL inside its root, rejecting `..` escapes and symlinks out.
    /// - Parameter followingFinalLink: `false` resolves only the parent folders, so a
    ///   symlink is addressed as itself (for delete).
    public func resolve(_ path: String, followingFinalLink: Bool = true) throws -> (url: URL, root: Root) {
        var root = sandbox
        var rest = path
        if path.hasPrefix("@") {
            let prefix = String(path.split(separator: "/", maxSplits: 1).first ?? "")
            guard let group = groups.first(where: { $0.prefix == prefix }) else { throw SandboxPathError.outsideSandbox }
            root = group
            rest = String(path.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        }
        let joined = root.url.appending(path: rest).standardizedFileURL
        let url: URL
        if followingFinalLink || joined.path == root.url.path {
            url = Self.resolvingLinks(joined)
        } else {
            url = Self.resolvingLinks(joined.deletingLastPathComponent()).appending(path: joined.lastPathComponent)
        }
        // Compare paths, not URLs: URL equality is sensitive to a trailing slash, which a
        // link pointing at an ancestor produces.
        let rootPath = root.url.path
        guard url.path == rootPath || url.path.hasPrefix(rootPath + "/") else {
            throw SandboxPathError.outsideSandbox
        }
        return (url, root)
    }

    /// `url` with every symlink followed, also when it doesn't exist: Foundation then leaves the
    /// links in its parent folders as they are, and `link-out/new.txt` would pass for a file inside.
    private static func resolvingLinks(_ url: URL) -> URL {
        var existing = url
        var missing: [String] = []
        while existing.pathComponents.count > 1, !FileManager.default.fileExists(atPath: existing.path) {
            missing.append(existing.lastPathComponent)
            existing.deleteLastPathComponent()
        }
        return missing.reversed().reduce(existing.resolvingSymlinksInPath()) { $0.appending(path: $1) }
    }

    /// The wire path of a URL inside `root`. Doesn't resolve the final component, so a
    /// symlink keeps its own path instead of its target's.
    public func relativePath(of url: URL, in root: Root) -> String {
        // Standardize the folder, not the URL: for a link whose target is missing Foundation keeps
        // the `/private` that it removes from the root's path.
        let path = url.path == root.url.path
            ? root.url.path
            : url.deletingLastPathComponent().standardizedFileURL.appending(path: url.lastPathComponent).path
        let relative = path.count > root.url.path.count ? String(path.dropFirst(root.url.path.count + 1)) : ""
        guard !root.prefix.isEmpty else { return relative }
        return relative.isEmpty ? root.prefix : root.prefix + "/" + relative
    }
}

public enum SandboxPathError: LocalizedError {
    case outsideSandbox

    public var errorDescription: String? {
        "That path is outside the app's sandbox."
    }
}

// MARK: - Finding databases

extension SandboxRoots {
    /// How far the search for databases goes, so a container full of cached files can't keep
    /// it busy: it stops after this many files and doesn't go deeper than this many folders.
    public static let databaseSearchFileLimit = 20_000
    public static let databaseSearchDepth = 10

    /// The SQLite databases in every root, by path. A file counts when it starts with
    /// SQLite's header, whatever its name; the `-wal`, `-shm` and `-journal` files next to a
    /// database are its parts, not databases.
    public func findDatabases() -> [DatabaseFile] {
        var found: [DatabaseFile] = []
        var examined = 0
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey, .contentModificationDateKey]
        for root in all {
            guard let enumerator = FileManager.default.enumerator(at: root.url, includingPropertiesForKeys: keys) else { continue }
            for case let url as URL in enumerator {
                if enumerator.level > Self.databaseSearchDepth {
                    enumerator.skipDescendants()
                    continue
                }
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      values.isRegularFile == true, values.isSymbolicLink != true else { continue }
                examined += 1
                if examined > Self.databaseSearchFileLimit { return found.sorted { $0.path < $1.path } }
                let name = url.lastPathComponent
                // A database is whole pages of at least 512 bytes, a power of two, so the size
                // rules out most files before one is opened.
                let size = values.fileSize ?? 0
                guard size >= 512, size.isMultiple(of: 512), !["-wal", "-shm", "-journal"].contains(where: name.hasSuffix),
                      SQLiteReader.hasHeader(url) else { continue }
                let wal = try? URL(filePath: url.path + "-wal").resourceValues(forKeys: [.fileSizeKey]).fileSize
                found.append(DatabaseFile(
                    path: relativePath(of: url, in: root), size: Int64(size),
                    modified: values.contentModificationDate, walSize: wal.map(Int64.init)
                ))
            }
        }
        return found.sorted { $0.path < $1.path }
    }
}
