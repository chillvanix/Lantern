//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// Where the running Lantern app listens for the `lantern-mcp` bridge.
public enum MCPEndpoint {
    /// Overrides the socket path (tests, or several Lantern builds side by side).
    public static let environmentKey = "LANTERN_MCP_SOCKET"

    /// `~/Library/Application Support/Lantern/mcp.sock`, next to Lantern's other files.
    public static var defaultSocketPath: String {
        URL.applicationSupportDirectory.appending(path: "Lantern/mcp.sock").path
    }

    /// The path from the environment, else the default.
    public static func socketPath(environment: [String: String] = ProcessInfo.processInfo.environment) -> String {
        environment[environmentKey].flatMap { $0.isEmpty ? nil : $0 } ?? defaultSocketPath
    }
}
