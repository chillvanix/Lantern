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

    static let list = Tool(
        name: "files_list",
        title: "List a folder",
        description: """
            Lists a folder in the app's sandbox: folders first, then files, by name. At the root, App \
            Groups appear as folders on Apple platforms; on Android, the data directory's root also \
            lists @external, @media and @device-protected storage when the app has them.
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "path": Schema.string("Folder path relative to the sandbox root, e.g. Library/Caches. Omit or \"\" for the root."),
        ]),
        annotations: .readOnly
    ) { call in
        let path = try call.arguments.string("path") ?? ""
        let listing = try await call.session().listDirectory(path)
        return [
            "path": .string(listing.path),
            "total_items": .integer(listing.items.count),
            "truncated": .bool(listing.items.count > itemLimit),
            "items": .array(listing.items.prefix(itemLimit).map(item)),
        ]
    }

    static let read = Tool(
        name: "files_read",
        title: "Read a file",
        description: """
            Reads the start of a file: as UTF-8 text when it is text (or encoding: "base64" to force \
            base64), cut at max_bytes ("truncated": true says so).
            """,
        inputSchema: Schema.object([
            "session_id": Schema.sessionID,
            "path": Schema.string("File path relative to the sandbox root, as files_list returns it."),
            "max_bytes": Schema.integer("Most bytes to return.", minimum: 1, maximum: 1_048_576, default: 65_536),
            "encoding": Schema.string("auto: text when the file is UTF-8, else base64.", oneOf: Encoding.allCases.map(\.rawValue)),
        ], required: ["path"]),
        annotations: .readOnly
    ) { call in
        let path = try call.arguments.requiredString("path")
        let limit = try call.arguments.integer("max_bytes", in: 1...1_048_576) ?? 65_536
        let encoding = try call.arguments.choice("encoding", as: Encoding.self) ?? .auto
        let contents = try await call.session().readFile(path)
        var fields = Output.bytes(contents.data, totalSize: Int(clamping: contents.totalSize), limit: limit, forceBase64: encoding == .base64)
        fields["path"] = .string(contents.path)
        return .object(fields)
    }

    static let delete = Tool(
        name: "files_delete",
        title: "Delete a file",
        description: "Deletes a file or a whole folder from the app's sandbox. A symbolic link is removed, not its target.",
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
