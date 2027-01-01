//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// A release version such as `0.6.1`, compared number by number (`0.10.0` is newer than `0.9.2`).
public struct ReleaseVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public let numbers: [Int]

    /// Reads `0.6.1` or a tag such as `v0.6.1`. Anything else, `development` included, is `nil`.
    public init?(_ string: String) {
        let trimmed = string.hasPrefix("v") ? string.dropFirst() : Substring(string)
        let parts = trimmed.split(separator: ".", omittingEmptySubsequences: false)
        let numbers = parts.compactMap { Int($0) }
        guard !parts.isEmpty, numbers.count == parts.count, numbers.allSatisfy({ $0 >= 0 }) else { return nil }
        self.numbers = numbers
    }

    public var description: String { numbers.map(String.init).joined(separator: ".") }

    /// Missing numbers count as zero, so `1.0` and `1.0.0` are the same version.
    public static func < (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool {
        for index in 0..<max(lhs.numbers.count, rhs.numbers.count) {
            let left = index < lhs.numbers.count ? lhs.numbers[index] : 0
            let right = index < rhs.numbers.count ? rhs.numbers[index] : 0
            if left != right { return left < right }
        }
        return false
    }

    public static func == (lhs: ReleaseVersion, rhs: ReleaseVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }

    public func hash(into hasher: inout Hasher) {
        var numbers = numbers
        while numbers.last == 0 { numbers.removeLast() }
        hasher.combine(numbers)
    }
}

/// The newest published release, as GitHub's `releases/latest` gives it.
public struct LatestRelease: Equatable, Sendable {
    public let version: ReleaseVersion
    /// The release's page, with its notes.
    public let page: URL

    public init(version: ReleaseVersion, page: URL) {
        self.version = version
        self.page = page
    }

    /// `GET /repos/{owner}/{repo}/releases/latest`, which leaves out drafts and pre-releases.
    public static let endpoint = URL(string: "https://api.github.com/repos/chillvanix/Lantern/releases/latest")!

    /// Reads the API's answer; `nil` when it isn't a release with a version tag.
    public init?(gitHubJSON data: Data) {
        struct Release: Decodable {
            let tag_name: String // swiftlint:disable:this identifier_name
            let html_url: URL // swiftlint:disable:this identifier_name
        }
        guard let release = try? JSONDecoder().decode(Release.self, from: data),
              let version = ReleaseVersion(release.tag_name) else { return nil }
        self.init(version: version, page: release.html_url)
    }
}

/// When to ask GitHub again: once a day is plenty for a tool released every few weeks, and
/// keeps Lantern from calling out every time it starts.
public enum UpdateSchedule {
    public static let interval: TimeInterval = 24 * 60 * 60

    public static func isDue(lastCheck: Date?, now: Date = .now) -> Bool {
        guard let lastCheck else { return true }
        // A clock set back makes the last check look like it's in the future: check anyway.
        return now.timeIntervalSince(lastCheck) >= interval || lastCheck > now
    }
}

/// A Lantern installed by Homebrew from this project's tap, which can update itself by running
/// `brew upgrade`. Found from the cask's install receipt, not from the app's path alone:
/// Homebrew's own `lantern` cask is a different app that installs to the same place.
public struct HomebrewInstall: Equatable, Sendable {
    /// The `brew` that installed the cask.
    public let brew: URL

    /// The cask's full name: the short `lantern` would be Homebrew's own cask.
    public static let cask = "chillvanix/tap/lantern"
    static let tap = "chillvanix/tap"

    /// Apple silicon, then Intel: where Homebrew lives unless installed somewhere unusual.
    public static let defaultPrefixes = [URL(filePath: "/opt/homebrew"), URL(filePath: "/usr/local")]

    /// The install that put the running app at `appURL`, or `nil`: not installed by Homebrew,
    /// installed from another tap, or this copy isn't the one Homebrew manages (a build from
    /// Xcode, a copy dragged elsewhere).
    public static func find(appURL: URL, prefixes: [URL] = defaultPrefixes) -> HomebrewInstall? {
        for prefix in prefixes {
            let metadata = prefix.appending(path: "Caskroom/lantern/.metadata")
            guard let receipt = try? Data(contentsOf: metadata.appending(path: "INSTALL_RECEIPT.json")),
                  tap(inReceipt: receipt) == Self.tap else { continue }
            let brew = prefix.appending(path: "bin/brew")
            guard FileManager.default.isExecutableFile(atPath: brew.path) else { continue }
            let config = try? Data(contentsOf: metadata.appending(path: "config.json"))
            let appDirectory = config.flatMap(appDirectory(inConfig:)) ?? "/Applications"
            let installed = URL(filePath: appDirectory).appending(path: "Lantern.app")
            guard installed.standardizedFileURL.path == appURL.standardizedFileURL.path else { continue }
            return HomebrewInstall(brew: brew)
        }
        return nil
    }

    /// The tap a cask came from: `source.tap` in `INSTALL_RECEIPT.json`.
    static func tap(inReceipt data: Data) -> String? {
        struct Receipt: Decodable {
            struct Source: Decodable { let tap: String? }
            let source: Source?
        }
        return (try? JSONDecoder().decode(Receipt.self, from: data))?.source?.tap
    }

    /// Where the cask put its app: `appdir` in the cask's `config.json`. Homebrew looks at what the
    /// install command said (`--appdir`), then `HOMEBREW_CASK_OPTS`, then its default.
    static func appDirectory(inConfig data: Data) -> String? {
        struct Config: Decodable {
            struct Directories: Decodable { let appdir: String? }
            let explicit: Directories?
            let env: Directories?
            let `default`: Directories?
        }
        guard let config = try? JSONDecoder().decode(Config.self, from: data) else { return nil }
        return config.explicit?.appdir ?? config.env?.appdir ?? config.default?.appdir
    }

    /// The shell script that updates Lantern once it has quit, then opens it again.
    ///
    /// It runs on its own after Lantern exits, so it leaves its outcome in a file (an
    /// ``UpdateOutcome``) that Lantern reads when it opens. A file, not a launch argument: the user
    /// may have opened Lantern again before Homebrew was done.
    ///
    /// Arguments, in order: the Lantern process to wait for, `brew`, the app, the log file, the
    /// outcome file.
    public static let updateScript = """
        pid="$1"; brew="$2"; app="$3"; log="$4"; outcome="$5"
        # Started from the app, the environment has none of Homebrew's PATH.
        export PATH="$(dirname "$brew"):/usr/bin:/bin:/usr/sbin:/sbin"
        export HOMEBREW_NO_ENV_HINTS=1
        # The system's own, never one Homebrew installed. Tests put a stand-in here.
        open="${LANTERN_OPEN:-/usr/bin/open}"
        # Wait for Lantern to quit, for at most a minute.
        tries=0
        while kill -0 "$pid" 2>/dev/null && [ "$tries" -lt 300 ]; do sleep 0.2; tries=$((tries + 1)); done
        version() { /usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$app/Contents/Info.plist" 2>/dev/null; }
        before="$(version)"
        # `brew update` first: on its own, `brew upgrade` refreshes the tap only once a day and
        # wouldn't see a release made since. It fails when any of the user's taps does, though this
        # one was refreshed, so only the upgrade decides.
        "$brew" update --quiet >"$log" 2>&1
        if "$brew" upgrade --cask \(cask) >>"$log" 2>&1; then
            # Homebrew is just as content when it has nothing newer.
            if [ "$(version)" = "$before" ]; then result=unchanged; else result=updated; fi
        else
            result=failed
        fi
        mkdir -p "$(dirname "$outcome")"
        printf '%s' "$result" >"$outcome"
        "$open" "$app"
        """
}

/// How an update ended, as the update script left it for Lantern to tell the user.
public enum UpdateOutcome: String, Sendable {
    case updated
    /// Homebrew had nothing newer: a release is published a little before its cask.
    case unchanged
    case failed

    /// Reads the outcome and removes the file, so it's told once; `nil` when there is none.
    public static func take(from file: URL) -> UpdateOutcome? {
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        try? FileManager.default.removeItem(at: file)
        return UpdateOutcome(rawValue: text.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
