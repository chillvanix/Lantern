//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit

/// The app's sandbox. Paths are relative to its root ("" is the root itself); shared
/// containers (App Groups) appear at the root as "@group.id" folders. The app refuses
/// anything that resolves outside these.
enum FileTools {
    static let all = [list, read, delete]

    /// Entries in one listing; a cache folder can hold tens of thousands.
    static let itemLimit = 1_000
    /// Most bytes `files_read` returns: as base64 they still fit a result (1 MB).
    static let readLimit = 524_288

    static let list = Tool(
        name: "files_list",
        title: "List a folder",
        description: "Lists a folder in the app's sandbox: folders first, then files, by name. At most 1000 items; offset gets the next ones.",
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "path": Schema.string("Folder path relative to the sandbox root, e.g. Library/Caches. Omit or \"\" for the root."),
            "offset": Schema.integer("How many items to skip, to go on after a truncated listing.", minimum: 0, default: 0),
        ]),
        annotations: .readOnly
    ) { call in
        let path = try call.arguments.string("path") ?? ""
        let offset = try call.arguments.integer("offset", in: 0...Int.max) ?? 0
        let listing = try await call.session().listDirectory(path)
        let items = listing.items.dropFirst(offset).prefix(itemLimit)
        return [
            "path": .string(listing.path),
            "total_items": .integer(listing.items.count),
            "offset": .integer(offset),
            "truncated": .bool(offset + items.count < listing.items.count),
            "items": .array(items.map(item)),
        ]
    }

    static let read = Tool(
        name: "files_read",
        title: "Read a file",
        description: """
            Reads a file from its start, or from offset: as UTF-8 text when it is text (or encoding: "base64" to \
            force base64), cut at max_bytes. "truncated": true says there is more: read on from offset + returned_bytes.
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "path": Schema.string("File path relative to the sandbox root, as files_list returns it."),
            "offset": Schema.integer("Byte to start at.", minimum: 0, default: 0),
            "max_bytes": Schema.integer("Most bytes to return.", minimum: 1, maximum: readLimit, default: 65_536),
            "encoding": Schema.string("auto: text when the file is UTF-8, else base64.", oneOf: Encoding.allCases.map(\.rawValue)),
        ], required: ["path"]),
        annotations: .readOnly
    ) { call in
        let path = try call.arguments.requiredString("path")
        let limit = try call.arguments.integer("max_bytes", in: 1...readLimit) ?? 65_536
        let encoding = try call.arguments.choice("encoding", as: Encoding.self) ?? .auto
        let offset = try call.arguments.integer("offset", in: 0...Int.max) ?? 0
        let contents = try await call.session().readFile(path, from: Int64(offset))
        let size = Int(clamping: contents.totalSize)
        guard offset <= size else { throw ToolError("`offset` (\(offset)) is past the end of the file, which has \(size) bytes.") }
        var fields = Output.bytes(contents.data, totalSize: size, offset: offset, limit: limit, forceBase64: encoding == .base64)
        fields["path"] = .string(contents.path)
        fields["offset"] = .integer(offset)
        return .object(fields)
    }

    static let delete = Tool(
        name: "files_delete",
        title: "Delete a file",
        description: """
            Deletes a file or a whole folder from the app's sandbox. A symbolic link is removed, not its target. \
            Waits up to a minute for the app to confirm.
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "path": Schema.string("Path relative to the sandbox root, as files_list returns it."),
        ], required: ["path"]),
        annotations: .destructive(idempotent: true)
    ) { call in
        let path = try call.arguments.requiredString("path")
        guard !path.trimmingCharacters(in: CharacterSet(charactersIn: "/ ")).isEmpty else {
            throw ToolError("Refusing to delete the sandbox root. Pass the path of what to delete.")
        }
        try await call.session().removeFile(path)
        return ["deleted": .string(path)]
    }

    enum Encoding: String, CaseIterable {
        case auto, base64
    }

    static func item(_ item: FileItem) -> JSONValue {
        [
            "name": .string(item.name),
            "path": .string(item.path),
            "is_directory": .bool(item.isDirectory),
            "is_symbolic_link": .bool(item.isSymbolicLink ?? false),
            "size": .init(item.isDirectory ? nil : item.size),
            "child_count": .init(item.childCount),
            "modified": .init(item.modified),
        ]
    }
}
