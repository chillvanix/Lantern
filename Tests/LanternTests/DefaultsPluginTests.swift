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

    /// A host confirms a write by finding the value in the next snapshot. Follows a date with
    /// milliseconds the whole way: host → wire → UserDefaults → snapshot → wire → host.
    @Test func writtenDateComesBackEquivalent() throws {
        let suite = "dev.lantern.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sent = PlistValue.date(try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-05-01T12:00:00.123Z"))

        let request = try Envelope(DefaultsChannel.self, host: .set(key: "at", value: sent, suite: suite))
        guard case .set(let key, let value, _) = try request.hostMessage(of: DefaultsChannel.self) else {
            Issue.record("Expected a set message")
            return
        }
        defaults.set(value.foundationValue, forKey: key)
        let reply = try Envelope(DefaultsChannel.self, device: .snapshot(DefaultsPlugin.snapshot(suite: suite)))
        guard case .snapshot(let snapshot) = try reply.deviceMessage(of: DefaultsChannel.self) else {
            Issue.record("Expected a snapshot")
            return
        }

        #expect(snapshot.contains("at", equivalentTo: sent))
    }
}
