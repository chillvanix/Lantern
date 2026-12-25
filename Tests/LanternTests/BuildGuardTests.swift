//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import Lantern

@Suite("Build guard")
struct BuildGuardTests {
    @Test(arguments: [true, false], [true, false])
    func neverStartsInAppStoreBuilds(isDebug: Bool, allows: Bool) {
        #expect(BuildGuard.decide(distribution: .appStore, isDebugBuild: isDebug, allowsReleaseBuilds: allows) != .start)
    }

    @Test(arguments: [BuildGuard.Distribution.testFlight, .provisioned])
    func stagingBuildsNeedAnExplicitOptIn(distribution: BuildGuard.Distribution) {
        #expect(BuildGuard.decide(distribution: distribution, isDebugBuild: false, allowsReleaseBuilds: false) != .start)
        #expect(BuildGuard.decide(distribution: distribution, isDebugBuild: false, allowsReleaseBuilds: true) == .start)
    }

    @Test func developmentBuildsStartWhenDebugOrOptedIn() {
        #expect(BuildGuard.decide(distribution: .development, isDebugBuild: true, allowsReleaseBuilds: false) == .start)
        #expect(BuildGuard.decide(distribution: .development, isDebugBuild: false, allowsReleaseBuilds: false) != .start)
        #expect(BuildGuard.decide(distribution: .development, isDebugBuild: false, allowsReleaseBuilds: true) == .start)
    }

    /// `UNUserNotificationCenter` raises an exception in a process that isn't an app.
    @Test func pushIsLeftOutOutsideAnApp() {
        let app = URL(filePath: "/Applications/Brew.app")
        #expect(PushPlugin.isSupported(bundleID: "com.coffee.brew", bundleURL: app))
        #expect(PushPlugin.isSupported(bundleID: "com.coffee.brew.widget", bundleURL: app.appending(path: "PlugIns/Widget.appex")))
        #expect(!PushPlugin.isSupported(bundleID: nil, bundleURL: URL(filePath: "/usr/local/bin")))
        #expect(!PushPlugin.isSupported(bundleID: "com.coffee.tool", bundleURL: URL(filePath: "/usr/local/bin")))
    }
}
