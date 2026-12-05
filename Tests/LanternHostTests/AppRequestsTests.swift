//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Testing

@Suite("Requests to the app")
@MainActor
struct AppRequestsTests {
    private let app = InMemoryApp()

    // MARK: Defaults

    /// Regression: `defaults_set` with `2026-05-01T12:00:00.123Z` waited out the timeout
    /// although the app had stored the value, because the date came back a few hundred
    /// nanoseconds off and the confirmation wanted it bit for bit.
    @Test func writingADateWithMillisecondsIsConfirmed() async throws {
        let date = try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse("2026-05-01T12:00:00.123Z")

        let snapshot = try await app.writeDefault("at", to: .date(date), suite: nil)
        #expect(snapshot.contains("at", equivalentTo: .date(date)))

        // Writing what a read returned (the tools' round trip) changes nothing and asks nothing.
        let written = app.receivedCount(of: .defaults)
        let stored = try #require(snapshot.entries.first { $0.key == "at" }?.value)
        _ = try await app.writeDefault("at", to: stored, suite: nil)
        #expect(app.receivedCount(of: .defaults) == written + 1, "only the fetch; the write is skipped")
    }

    @Test func writesNestedValuesToTheNamedSuite() async throws {
        let value = PlistValue.dictionary(["seen": .array([.date(Date(timeIntervalSince1970: 1_800_000_000.5)), .double(0.1)])])

        let snapshot = try await app.writeDefault("tips", to: value, suite: "group.brew")

        #expect(snapshot.suite == "group.brew")
        #expect(app.defaults["group.brew"]?["tips"]?.isEquivalent(to: value) == true)
        #expect(app.defaults[nil]?["tips"] == nil)
    }

    /// An Android app answers a write it can't carry out with `failure`; the request fails
    /// at once with the app's reason instead of waiting for a snapshot that never comes.
    @Test func aRefusedWriteFailsWithTheAppsReason() async throws {
        app.unstorableKinds = [.date]

        await #expect(throws: SessionError.refused("This store can't hold a Date value.")) {
            try await app.writeDefault("at", to: .date(.now), suite: nil)
        }
        #expect(app.defaults[nil]?["at"] == nil)
        #expect(app.replies.pendingCount == 0)
    }

    @Test func deleteReportsWhetherTheKeyWasSet() async throws {
        app.defaults[nil] = ["onboarded": .bool(true)]

        #expect(try await app.deleteDefault("onboarded", suite: nil))
        #expect(app.defaults[nil]?["onboarded"] == nil)
        #expect(try await app.deleteDefault("onboarded", suite: nil) == false)
    }

    @Test func defaultsSnapshotsAreSharedWithTheWindow() async throws {
        _ = try await app.fetchDefaults(suite: nil)

        // The answer reached the window in the same turn it answered the request.
        #expect(app.windowMessages.map(\.plugin) == [.defaults])
    }

    // MARK: Files

    @Test func folderListingsAreTheCallersOnly() async throws {
        app.files = ["Documents/a.txt": Data("a".utf8), "Documents/b.txt": Data("bb".utf8)]

        let listing = try await app.listDirectory("Documents")

        #expect(listing.items.map(\.name) == ["a.txt", "b.txt"])
        #expect(app.windowMessages.isEmpty, "an agent's listing must not move the window's file browser")
    }

    @Test func readsAFileOrReportsTheAppsReason() async throws {
        app.files = ["Documents/a.txt": Data("hello".utf8)]

        #expect(try await app.readFile("Documents/a.txt").data == Data("hello".utf8))
        await #expect(throws: SessionError.refused("No such file.")) { try await app.readFile("Documents/missing.txt") }
        #expect(app.windowMessages.isEmpty, "an error about a file the user never opened must not show an alert")
    }

    @Test func removingAnItemReturnsItsParentsNewListing() async throws {
        app.files = ["Documents/a.txt": Data(), "Documents/b.txt": Data()]

        let parent = try await app.removeItem(at: "Documents/a.txt")

        #expect(parent.path == "Documents")
        #expect(parent.items.map(\.name) == ["b.txt"])
    }

    // MARK: Network, logs, push

    @Test func clearsAndPushRequestsWaitForTheApp() async throws {
        try await app.clearNetworkHistory()
        try await app.clearLogHistory()
        #expect(try await app.fetchPushStatus().delivered.count == 2)
        #expect(try await app.clearDeliveredNotificationsAndWait().delivered.isEmpty)
    }

    // MARK: Failures

    @Test func anUnreachableAppIsReportedWithoutSending() async {
        app.isReachable = false

        await #expect(throws: SessionError.disconnected(appName: "Brew")) { try await app.fetchDefaults(suite: nil) }
        #expect(app.receivedCount(of: .defaults) == 0)
    }

    @Test func aSilentAppTimesOut() async {
        app.isSilent = true

        await #expect(throws: SessionError.timedOut(appName: "Brew")) {
            try await app.request(LogsChannel.self, .clear, timeout: .milliseconds(50)) { _ in () }
        }
        #expect(app.replies.pendingCount == 0)
    }

    @Test func aChangeTooLargeForTheWireIsRefused() async {
        let huge = PlistValue.data(Data(count: WireFrame.maximumHostMessageLength))

        await #expect(throws: SessionError.tooLarge(limit: WireFrame.maximumHostMessageLength)) {
            try await app.request(DefaultsChannel.self, .set(key: "blob", value: huge, suite: nil)) { _ in () }
        }
        #expect(app.receivedCount(of: .defaults) == 0)
    }
}
