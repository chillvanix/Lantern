//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import AppKit
import LanternHost

/// Tells the user when a newer Lantern is out, and updates a Homebrew install in one click:
/// Lantern quits, `brew upgrade` runs, Lantern opens again.
///
/// GitHub is asked at most once a day, and never by an `-isolated` copy or a debug build;
/// the menu's "Check for Updates…" asks right away.
@Observable
final class Updater {
    /// A release newer than this copy, not dismissed by the user.
    private(set) var available: LatestRelease?
    /// The Homebrew install that can update this copy in place; `nil` means "download it".
    let homebrew = HomebrewInstall.find(appURL: Bundle.main.bundleURL)
    /// What `brew` printed when the last update failed.
    var failureLog: URL?
    /// The answer to a "Check for Updates…" from the menu, or how an update ended; shown as an alert.
    var message: String?
    private(set) var isUpdating = false

    static let current = ReleaseVersion(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")

    private enum Key {
        static let isAutomatic = "checksForUpdates"
        static let lastCheck = "lastUpdateCheck"
        static let latestTag = "latestReleaseTag"
        static let latestPage = "latestReleasePage"
        static let dismissed = "dismissedReleaseTag"
    }

    private static let logFile = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs/Lantern-update.log")
    /// Where the update script leaves how it went.
    private static let outcomeFile = URL.applicationSupportDirectory.appending(path: "Lantern/update-outcome")

    private let defaults = UserDefaults.standard

    var checksAutomatically: Bool {
        get { access(keyPath: \.checksAutomatically); return defaults.object(forKey: Key.isAutomatic) as? Bool ?? true }
        set { withMutation(keyPath: \.checksAutomatically) { defaults.set(newValue, forKey: Key.isAutomatic) } }
    }

    init() {
        // What the last check found, so the banner is there right after a relaunch.
        if let tag = defaults.string(forKey: Key.latestTag), let version = ReleaseVersion(tag),
           let page = defaults.url(forKey: Key.latestPage) {
            show(LatestRelease(version: version, page: page))
        }
        #if DEBUG
        // `-simulateUpdate 9.9.9`: shows the banner without a release, for checking the UI.
        if let tag = defaults.string(forKey: "simulateUpdate"), let version = ReleaseVersion(tag) {
            available = LatestRelease(version: version, page: URL(string: "https://github.com/chillvanix/Lantern/releases")!)
        }
        #endif
    }

    /// Checks now and then, while Lantern runs: it's often left open for days.
    func start() {
        #if DEBUG
        return
        #else
        guard !Workspace.isIsolated else { return }
        reportLastUpdate()
        Task {
            // The user may have opened Lantern again before Homebrew was done. The script then
            // brings this copy to the front when it finishes.
            for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
                reportLastUpdate()
            }
        }
        Task {
            while !Task.isCancelled {
                if checksAutomatically, UpdateSchedule.isDue(lastCheck: defaults.object(forKey: Key.lastCheck) as? Date) {
                    _ = try? await check()
                }
                try? await Task.sleep(for: .seconds(60 * 60))
            }
        }
        #endif
    }

    /// Tells how the update that quit Lantern went, once.
    private func reportLastUpdate() {
        guard let outcome = UpdateOutcome.take(from: Self.outcomeFile) else { return }
        isUpdating = false
        switch outcome {
        case .failed:
            failureLog = Self.logFile
        case .unchanged:
            message = "Homebrew doesn't have the new version yet. Try again a little later."
        case .updated:
            // Opened again by the script, this is the new version and there's nothing to say.
            let plist = Bundle.main.bundleURL.appending(path: "Contents/Info.plist")
            let installed = NSDictionary(contentsOf: plist)?["CFBundleShortVersionString"] as? String
            guard let installed = installed.flatMap(ReleaseVersion.init), let current = Self.current, installed > current else { return }
            message = "Lantern \(installed) is installed, but this is still \(current). Quit Lantern and open it again to use the new version."
        }
    }

    /// "Check for Updates…": asks now, and says the outcome either way.
    func checkFromMenu() {
        Task {
            do {
                let release = try await check()
                if let current = Self.current, release.version > current {
                    // Asked for, so shown again even if dismissed before.
                    defaults.removeObject(forKey: Key.dismissed)
                    show(release)
                    message = "Lantern \(release.version) is available. You have \(current)."
                } else {
                    message = "Lantern \(Self.current?.description ?? "") is the latest version."
                }
            } catch {
                message = "Couldn't check for updates: \(error.localizedDescription)"
            }
        }
    }

    @discardableResult
    private func check() async throws -> LatestRelease {
        var request = URLRequest(url: LatestRelease.endpoint, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        // GitHub's API refuses requests without one.
        request.setValue("Lantern/\(Self.current?.description ?? "development")", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let release = LatestRelease(gitHubJSON: data) else {
            throw URLError(.badServerResponse)
        }
        defaults.set(Date.now, forKey: Key.lastCheck)
        defaults.set(release.version.description, forKey: Key.latestTag)
        defaults.set(release.page, forKey: Key.latestPage)
        show(release)
        return release
    }

    private func show(_ release: LatestRelease) {
        guard let current = Self.current, release.version > current,
              defaults.string(forKey: Key.dismissed) != release.version.description else {
            available = nil
            return
        }
        available = release
    }

    /// "Not now" for this release: the next one shows the banner again.
    func dismiss() {
        guard let available else { return }
        defaults.set(available.version.description, forKey: Key.dismissed)
        self.available = nil
    }

    /// Starts the update script and quits; the script waits for Lantern to be gone, so `brew`
    /// can replace the app, and opens it again whether the update worked or not.
    func updateAndRelaunch() {
        guard let homebrew, !isUpdating else { return }
        isUpdating = true
        let process = Process()
        process.executableURL = URL(filePath: "/bin/sh")
        process.arguments = [
            "-c", HomebrewInstall.updateScript, "lantern-update",
            String(ProcessInfo.processInfo.processIdentifier), homebrew.brew.path, Bundle.main.bundlePath,
            Self.logFile.path, Self.outcomeFile.path,
        ]
        // Not tied to Lantern's pipes: it has to outlive the app.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            NSApplication.shared.terminate(nil)
        } catch {
            isUpdating = false
            message = "Couldn't start the update: \(error.localizedDescription)"
        }
    }

    /// The command to update by hand, for the failure alert.
    static let manualCommand = "brew upgrade --cask \(HomebrewInstall.cask)"
}
