//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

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
}
