//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

// What the device prints while Lantern's agent is installed and started, read into values.
// Like ADBOutput.swift, kept apart from running the commands so each format is tested with
// captured text.

/// An app the user installed on a device (not one of the system's), as the agent sees it.
public struct AndroidInstalledApp: Hashable, Sendable, Identifiable {
    public let packageName: String
    /// Whether the agent can run in it: `run-as`, which installing the agent needs, works
    /// only for debuggable apps, and ART attaches agents only to them.
    public let isDebuggable: Bool
    /// Whether a process of the app runs now, so the agent could be attached to it.
    public let isRunning: Bool

    public var id: String { packageName }

    public init(packageName: String, isDebuggable: Bool, isRunning: Bool) {
        self.packageName = packageName
        self.isDebuggable = isDebuggable
        self.isRunning = isRunning
    }

    /// One shell loop on the device that prints `<package> <debuggable|-> <running|->` per
    /// app, instead of three adb calls per app: a phone easily has a hundred.
    static let listingCommand = """
        for p in $(pm list packages -3 | cut -d: -f2); do \
        d=-; run-as $p true 2>/dev/null && d=debuggable; \
        r=-; pidof $p >/dev/null && r=running; \
        echo "$p $d $r"; done; true
        """

    /// Parses ``listingCommand``'s output, sorted by package name. Lines that don't have the
    /// three fields (a warning the shell printed) are skipped.
    static func parseListing(_ text: String) -> [AndroidInstalledApp] {
        text.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: " ").map(String.init)
            guard fields.count == 3 else { return nil }
            return AndroidInstalledApp(packageName: fields[0], isDebuggable: fields[1] == "debuggable", isRunning: fields[2] == "running")
        }
        .sorted { $0.packageName < $1.packageName }
    }
}

/// The Android release a device runs.
public struct AndroidVersion: Hashable, Sendable {
    /// "16"
    public let release: String
    /// 36
    public let apiLevel: Int

    public init(release: String, apiLevel: Int) {
        self.release = release
        self.apiLevel = apiLevel
    }

    /// "Android 16 (API 36)", the way Lantern names an Android system everywhere
    /// (docs/protocol.md §10.1 writes `systemVersion` the same way).
    public var displayName: String { "Android \(release) (API \(apiLevel))" }

    /// Prints the release, then the API level, one per line.
    static let command = "getprop ro.build.version.release; getprop ro.build.version.sdk"

    /// Parses ``command``'s output; `nil` when the API level isn't a number.
    static func parse(_ text: String) -> AndroidVersion? {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.count >= 2, let apiLevel = Int(lines[1]) else { return nil }
        return AndroidVersion(release: lines[0], apiLevel: apiLevel)
    }
}

/// What the agent needs to know about an installed app, read from `dumpsys package <name>`.
struct AndroidPackageFacts: Equatable {
    let isDebuggable: Bool
    /// The ABI of the app's native code, or `nil` for an app without any, whose processes
    /// run as the device's primary ABI.
    let primaryABI: String?

    /// Reads `dumpsys package <packageName>`, which looks like:
    ///
    /// ```
    ///   Package [dev.lantern.demo.nosdk] (5536341):
    ///     primaryCpuAbi=arm64-v8a
    ///     pkgFlags=[ DEBUGGABLE HAS_CODE ALLOW_CLEAR_USER_DATA ALLOW_BACKUP ]
    /// ```
    ///
    /// Only the lines from the package's own header on count: the dump starts with the
    /// activity resolvers, which name other packages. Returns `nil` when the package isn't
    /// installed (dumpsys then prints `Unable to find package`, and no header).
    static func parse(_ dump: String, packageName: String) -> AndroidPackageFacts? {
        let lines = dump.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .drop { !$0.hasPrefix("Package [\(packageName)]") }
        guard !lines.isEmpty else { return nil }
        let flags = lines.first { $0.hasPrefix("pkgFlags=") }
            .map { $0.drop { $0 != "[" }.dropFirst().prefix { $0 != "]" } }
            .map { $0.split(separator: " ").map(String.init) } ?? []
        let abi = lines.first { $0.hasPrefix("primaryCpuAbi=") }.map { String($0.dropFirst("primaryCpuAbi=".count)) }
        return AndroidPackageFacts(
            isDebuggable: flags.contains("DEBUGGABLE"),
            primaryABI: abi.flatMap { $0.isEmpty || $0 == "null" ? nil : $0 }
        )
    }
}

/// `cmd package resolve-activity --brief`'s answer: the activity the app's icon starts.
enum AndroidLauncherActivity {
    static func command(for packageName: String) -> String {
        "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.LAUNCHER \(packageName)"
    }

    /// The last line naming the package, as `package/class`:
    ///
    /// ```
    /// priority=0 preferredOrder=0 match=0x108000 specificIndex=-1 isDefault=true
    /// dev.lantern.demo.nosdk/.MainActivity
    /// ```
    ///
    /// `nil` when the app has no launcher activity (`No activity found`).
    static func parse(_ text: String, packageName: String) -> String? {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { $0.hasPrefix("\(packageName)/") }
    }
}
