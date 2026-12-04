//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// One MCP tool: its contract (name, schema, hints) and the code that runs it. A tool's result
/// is a ``JSONValue`` written out as a literal, so the shape the model sees (and docs/mcp.md
/// documents) is visible in one place; it reaches the model as compact JSON text.
public struct Tool: Sendable {
    public let name: String
    public let title: String
    public let description: String
    /// A JSON Schema object for the arguments.
    public let inputSchema: JSONValue
    public let annotations: Annotations
    /// Runs on the main actor: the inspector is the app's model, which lives there.
    let run: @MainActor @Sendable (ToolCall) async throws -> JSONValue

    public init(
        name: String, title: String, description: String, inputSchema: JSONValue, annotations: Annotations,
        run: @escaping @MainActor @Sendable (ToolCall) async throws -> JSONValue
    ) {
        self.name = name
        self.title = title
        self.description = description
        self.inputSchema = inputSchema
        self.annotations = annotations
        self.run = run
    }

    /// MCP's behaviour hints. Clients use them to decide what needs a confirmation, so they
    /// must be honest: a tool that can lose data says so.
    public struct Annotations: Sendable, Hashable {
        public let readOnly: Bool
        public let destructive: Bool
        public let idempotent: Bool

        /// Only reads. (Asking the app for fresh state counts as reading.)
        public static let readOnly = Annotations(readOnly: true, destructive: false, idempotent: true)

        /// Changes something without losing anything that was there.
        public static func additive(idempotent: Bool) -> Annotations {
            Annotations(readOnly: false, destructive: false, idempotent: idempotent)
        }

        /// Deletes or overwrites something.
        public static func destructive(idempotent: Bool) -> Annotations {
            Annotations(readOnly: false, destructive: true, idempotent: idempotent)
        }
    }

    /// The `tools/list` entry.
    var definition: JSONValue {
        [
            "name": .string(name),
            "title": .string(title),
            "description": .string(description),
            "inputSchema": inputSchema,
            "annotations": [
                "title": .string(title),
                "readOnlyHint": .bool(annotations.readOnly),
                "destructiveHint": .bool(annotations.destructive),
                "idempotentHint": .bool(annotations.idempotent),
                // Everything happens on this Mac, to apps the user is debugging.
                "openWorldHint": false,
            ],
        ]
    }

    /// Argument names the schema declares, and which of them are required.
    var declaredArguments: (all: Set<String>, required: [String]) {
        let properties = inputSchema["properties"].flatMap { value -> Set<String>? in
            if case .object(let fields) = value { Set(fields.keys) } else { nil }
        } ?? []
        let required = inputSchema["required"].flatMap { value -> [String]? in
            guard case .array(let names) = value else { return nil }
            return names.compactMap { if case .string(let name) = $0 { name } else { nil } }
        } ?? []
        return (properties, required)
    }
}

/// A failure the model can act on: the message says what was wrong and what to do instead.
public struct ToolError: LocalizedError, Sendable, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }

    public var errorDescription: String? { message }
}
