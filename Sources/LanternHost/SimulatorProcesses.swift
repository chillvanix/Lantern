//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// Which apps are running in a booted Simulator, so the Mac app can offer the ones it can't
/// see yet (no SDK, not relaunched with Lantern) right in the sidebar.
public enum SimulatorProcesses {
    /// Reads `xcrun simctl spawn <udid> launchctl list`: tab-separated `PID  Status  Label`
    /// lines, where each app is a `UIKitApplication:<bundle ID>[<hash>][rb-legacy]` job and a
    /// `-` instead of a PID means it isn't running.
    public static func runningBundleIDs(inLaunchctlList output: String) -> Set<String> {
        let prefix = "UIKitApplication:"
        var bundleIDs = Set<String>()
        for line in output.split(whereSeparator: \.isNewline) {
            let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard fields.count >= 3, Int(fields[0]) != nil else { continue }
            let label = fields[2]
            guard label.hasPrefix(prefix) else { continue }
            let bundleID = label.dropFirst(prefix.count).prefix { $0 != "[" }
            if !bundleID.isEmpty { bundleIDs.insert(String(bundleID)) }
        }
        return bundleIDs
    }

    /// Whether a session is that Simulator app: same bundle ID, running in a Simulator, that
    /// one. A Simulator session from an SDK too old to say which Simulator counts for any; a
    /// device or Mac session (no Simulator at all) never does.
    public static func session(
        bundleID: String, isSimulator: Bool, simulatorUDID: String?, isApp appBundleID: String, on udid: String
    ) -> Bool {
        bundleID == appBundleID && isSimulator && (simulatorUDID == nil || simulatorUDID == udid)
    }

    /// The filter of the Simulator apps list: name or bundle ID containing the query, ignoring
    /// case and diacritics. An empty query keeps everything.
    public static func app(named name: String, bundleID: String, matches query: String) -> Bool {
        let query = query.trimmingCharacters(in: .whitespaces)
        return query.isEmpty
            || name.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
            || bundleID.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}
