//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import Testing
@testable import Lantern
@testable import LanternKit

@Suite("Defaults plugin")
struct DefaultsPluginTests {
    @Test func snapshotsASuiteWithTypedValues() throws {
        let suite = "dev.lantern.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "onboarded")
        defaults.set(3, forKey: "launches")
        defaults.set(["theme": "dark"], forKey: "settings")

        let snapshot = DefaultsPlugin.snapshot(suite: suite)

        #expect(snapshot.suite == suite)
        #expect(snapshot.entries.map(\.key) == ["launches", "onboarded", "settings"])
        #expect(snapshot.entries.first { $0.key == "onboarded" }?.value == .bool(true))
        #expect(snapshot.entries.first { $0.key == "settings" }?.value == .dictionary(["theme": .string("dark")]))
    }
}
