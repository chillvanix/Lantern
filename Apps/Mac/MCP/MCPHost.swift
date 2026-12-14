//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternMCP
import Observation

/// Serves MCP while Lantern is open, so an agent can see and do what the window can.
///
/// Agents start `lantern-mcp` (in this app's Contents/MacOS), which connects here over a Unix
/// socket that only this user can open. No network port is opened. Each connection gets its
/// own server; all of them work on the same workspace as the window. The socket file is left
/// behind when the app quits; the next launch finds nothing listening there and replaces it.
@MainActor @Observable
final class MCPHost {
    @ObservationIgnored private var listener: MCPSocketListener?
    @ObservationIgnored private var retrying: Task<Void, Never>?
    private static let retryInterval = Duration.seconds(5)

    /// Why agents can't reach this copy of Lantern, when the server couldn't start. The Help
    /// menu shows it next to the setup command, so the user learns it before an agent fails.
    private(set) var failure: String?

    /// The bridge agents launch.
    static var bridgeURL: URL { Bundle.main.bundleURL.appending(path: "Contents/MacOS/lantern-mcp") }

    /// Why a setup command would break, when Lantern runs from where it won't stay: a copy macOS
    /// translocated (a random path, new on each launch) or the mounted disk image.
    static var setupUnavailable: String? {
        let url = Bundle.main.bundleURL
        let isReadOnly = (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly) ?? false
        guard isReadOnly || url.path.contains("/AppTranslocation/") else { return nil }
        return "Move Lantern to Applications to set up MCP"
    }

    /// Registers Lantern with Claude Code for every folder (`--scope user`; the default scope is
    /// the current folder only). Other clients take the same path as their command.
    static var claudeSetupCommand: String {
        "claude mcp add --scope user lantern -- '\(bridgeURL.path.replacingOccurrences(of: "'", with: "'\\''"))'"
    }

    /// Starts serving, and keeps trying while another copy of Lantern holds the socket, so this
    /// one takes over once that copy quits. The Help menu follows `failure` as it changes.
    func start(serving workspace: Workspace) {
        guard retrying == nil else { return }
        retrying = Task {
            while !Task.isCancelled, !listen(serving: workspace) {
                try? await Task.sleep(for: Self.retryInterval)
            }
        }
    }

    /// Binds the socket; `true` once agents can connect.
    private func listen(serving workspace: Workspace) -> Bool {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
        do {
            listener = try MCPSocketListener { channel in
                Task { await MCPServer.serve(channel, inspector: workspace, version: version) }
            }
            failure = nil
            return true
        } catch {
            // A second copy of Lantern, or an unwritable Application Support: the window works
            // regardless, and the bridge tells the agent Lantern isn't reachable.
            failure = error.localizedDescription
            return false
        }
    }
}
