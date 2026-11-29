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
    Lantern.start(.init(allowsReleaseBuilds: true))
}

/// The SDK's runtime class, under the SDK's module name (this copy's is `LanternInjected`).
/// Objective-C registers every image's classes when it's mapped, before any constructor runs.
private var appEmbedsLantern: Bool {
    objc_lookUpClass("_TtC7Lantern14LanternRuntime") != nil
}
