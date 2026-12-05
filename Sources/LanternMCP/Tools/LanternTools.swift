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
        + PushTools.all
        + SimulatorTools.all
        + AndroidTools.all

    /// Read by the model when it connects: where to start and how ids flow between tools.
    public static let instructions = """
        Lantern inspects running iOS and Android apps: their defaults (SharedPreferences and \
        DataStore on Android), network traffic, response mocks, logs, files and push notifications. \
        Start with list_sessions; an app built without Lantern can be started with it through \
        simulator_relaunch_with_lantern (iOS Simulator) or android_relaunch_with_lantern. Most tools \
        take a session_id, optional when exactly one app is connected. Ids in results (session_id, \
        request_id, rule_id) are what other tools take. Lists return the most recent matches, \
        oldest first, with total_matches telling how many there were.
        """
}
