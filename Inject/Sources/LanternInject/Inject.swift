//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternInjected
import ObjectiveC

/// Called from the library's constructor in every process launched with it inserted.
@_cdecl("lantern_inject_start")
public func lanternInjectStart() {
    let bundleID = Bundle.main.bundleIdentifier ?? ""
    // Only apps: launchd may hand the library to helpers and extensions, and Apple's own
    // apps aren't what anyone is debugging.
    guard Bundle.main.bundlePath.hasSuffix(".app"), !bundleID.hasPrefix("com.apple.") else { return }
    // An app that embeds the SDK starts it itself, with its own configuration; a second
    // copy would open a second session and capture everything twice.
    if appEmbedsLantern {
        fputs("[Lantern] \(bundleID) embeds the Lantern SDK; the injected copy stays off.\n", stderr)
        return
    }
    // The app wasn't built for Lantern, so there's no DEBUG flag to go by. Simulator-only
    // either way: BuildGuard treats every Simulator build as development.
    // Every session by default: without the SDK there's no `instrument(_:)` or monitor to
    // reach the app's own sessions (Alamofire's among them), and mocks need them.
    Lantern.start(.init(interceptsAllSessions: interceptsAllSessions, allowsReleaseBuilds: true))
}

/// `LANTERN_INTERCEPT_ALL_SESSIONS=0` (the Mac app's "Capture all sessions" switch, or a
/// scheme variable) keeps the app's own sessions, and their certificate pinning, untouched.
private var interceptsAllSessions: Bool {
    ProcessInfo.processInfo.environment["LANTERN_INTERCEPT_ALL_SESSIONS"] != "0"
}

/// The SDK's runtime class, under the SDK's module name (this copy's is `LanternInjected`).
/// Objective-C registers every image's classes when it's mapped, before any constructor runs.
private var appEmbedsLantern: Bool {
    objc_lookUpClass("_TtC7Lantern14LanternRuntime") != nil
}
