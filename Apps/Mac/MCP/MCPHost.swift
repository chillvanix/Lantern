//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternMCP

/// Serves MCP while Lantern is open, so an agent can see and do what the window can.
///
/// Agents start `lantern-mcp` (in this app's Contents/MacOS), which connects here over a Unix
/// socket that only this user can open. No network port is opened. Each connection gets its
/// own server; all of them work on the same workspace as the window. The socket file is left
/// behind when the app quits; the next launch finds nothing listening there and replaces it.
@MainActor
final class MCPHost {
    private var listener: MCPSocketListener?

    /// The bridge agents launch.
    static var bridgeURL: URL { Bundle.main.bundleURL.appending(path: "Contents/MacOS/lantern-mcp") }

    /// Registers Lantern with Claude Code; other clients take the same path as their command.
    static var claudeSetupCommand: String {
        "claude mcp add lantern -- '\(bridgeURL.path.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    func start(serving workspace: Workspace) {
        guard listener == nil else { return }
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        do {
            listener = try MCPSocketListener { channel in
                Task { await MCPServer.serve(channel, inspector: workspace, version: version) }
            }
        } catch {
            // A second copy of Lantern, or an unwritable Application Support: the window works
            // regardless, and the bridge tells the agent Lantern isn't reachable.
            print("Lantern: MCP server not started: \(error.localizedDescription)")
        }
    }
}
