//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

/// Every tool Lantern offers, in the order `tools/list` presents them. docs/mcp.md is the
/// contract for these names, arguments and results; every Lantern host implements the same.
public enum LanternTools {
    public static let all: [Tool] = SessionTools.all
        + DefaultsTools.all
        + NetworkTools.all
        + MockTools.all
        + LogTools.all
        + FileTools.all
        + DatabaseTools.all
        + PushTools.all
        + SimulatorTools.all

    /// Read by the model when it connects: where to start and how ids flow between tools.
    public static let instructions = """
        Lantern inspects running apps (iOS today; the same tools serve other platforms): their \
        defaults, network traffic, response mocks, logs, files, SQLite databases and push notifications. Start with \
        list_sessions. Most tools take a session_id, optional when exactly one app is connected. \
        Ids in results (session_id, request_id, rule_id) are what other tools take. Lists return \
        the most recent matches, oldest first, with total_matches telling how many there were.
        """
}
