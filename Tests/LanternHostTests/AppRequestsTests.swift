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

    /// Regression: two deletes in one folder at once both took the first listing, so the
    /// second was confirmed before the app had deleted anything for it.
    @Test func parallelDeletesInOneFolderGetTheirOwnListings() async throws {
        app.files = ["Documents/a.txt": Data(), "Documents/b.txt": Data(), "Documents/c.txt": Data()]

        async let first = app.removeItem(at: "Documents/a.txt")
        async let second = app.removeItem(at: "Documents/b.txt")
        let (afterFirst, afterSecond) = try await (first, second)

        // Either may reach the app first; each listing is the one taken after its own delete.
        #expect(!afterFirst.items.map(\.name).contains("a.txt"))
        #expect(!afterSecond.items.map(\.name).contains("b.txt"))
        #expect(Set([afterFirst.items.count, afterSecond.items.count]) == [1, 2])
    }

    @Test func pathsAreSentTheWayTheAppWritesThem() async throws {
        app.files = ["Documents/a.txt": Data("hello".utf8)]

        let contents = try await app.readFile("/Documents/./a.txt")

        #expect(contents.data == Data("hello".utf8))
        let sent = try #require(app.received.last).hostMessage(of: FilesChannel.self)
        guard case .read(let path) = sent else {
            Issue.record("sent \(sent) instead of a read")
            return
        }
        #expect(path == "Documents/a.txt")
        #expect(InMemoryApp.sandboxPath("./Library//Caches/") == "Library/Caches")
        #expect(InMemoryApp.sandboxPath("/") == "")
    }

    /// Regression: the file the window was opening at the same moment was returned to the agent
    /// as the one it asked for.
    @Test func aReadIgnoresTheContentsOfAnotherFile() async throws {
        app.files = ["Documents/a.txt": Data("a".utf8)]
        app.answerDelay = .milliseconds(50)

        async let contents = app.readFile("/Documents/a.txt")
        while app.received.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        try app.send(FilesChannel.self, .contents(FileContents(path: "Documents/b.txt", data: Data("b".utf8), totalSize: 1)))

        #expect(try await contents.data == Data("a".utf8))
        #expect(app.windowMessages.count == 1, "the window still gets the file it opened")
    }

    @Test func aReadFromAnOffsetAsksForAChunk() async throws {
        app.files = ["log.txt": Data("0123456789".utf8)]
        let contents = try await app.readFile("log.txt", from: 7)
        #expect(contents.data == Data("789".utf8))
        #expect(contents.totalSize == 10)
        await #expect(throws: SessionError.refused("No such file.")) { try await app.readFile("gone.txt", from: 7) }
    }

    /// Regression: a listing asked for by the window just before looked like the confirmation.
    @Test func aListingThatStillHasTheItemDoesNotConfirmADelete() async throws {
        app.files = ["Documents/a.txt": Data()]
        app.isSilent = true
        let item = FileItem(name: "a.txt", path: "Documents/a.txt", isDirectory: false, size: 0, modified: nil, childCount: nil)

        let delete = Task { try await app.removeItem(at: "Documents/a.txt", timeout: .milliseconds(150)) }
        while app.received.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        try app.send(FilesChannel.self, .listing(DirectoryListing(path: "Documents", items: [item])))

        await #expect(throws: SessionError.deleteUnconfirmed(appName: "Brew", path: "Documents/a.txt")) { try await delete.value }
    }

    @Test func aCancelledDeleteIsNotSent() async {
        app.files = ["Documents/a.txt": Data()]
        let delete = Task { try await app.removeItem(at: "Documents/a.txt") }
        delete.cancel()
        await #expect(throws: (any Error).self) { try await delete.value }
        #expect(app.received.isEmpty && app.files.count == 1)
    }

    @Test func aStatusFromBeforeTheClearDoesNotConfirmIt() async throws {
        app.answerDelay = .milliseconds(50)
        let old = DeliveredNotification(
            id: "old", date: .now.addingTimeInterval(-60), title: "", subtitle: "", body: "", categoryIdentifier: "",
            threadIdentifier: "", userInfoJSON: nil, isRemote: false
        )
        async let status = app.clearDeliveredNotificationsAndWait()
        while app.received.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        try app.send(PushChannel.self, .status(PushStatus(
            authorization: .authorized, alertsEnabled: true, badgesEnabled: true, soundsEnabled: true,
            isRegisteredForRemoteNotifications: false, delivered: [old]
        )))
        #expect(try await status.delivered.isEmpty)
    }

    @Test func aLateAnswerDoesNotReachTheWindow() async throws {
        app.files = ["Documents/a.txt": Data()]
        app.answerDelay = .milliseconds(100)

        await #expect(throws: SessionError.timedOut(appName: "Brew")) {
            try await app.request(FilesChannel.self, .list(path: "Documents"), delivery: .exclusive, timeout: .milliseconds(10)) { message in
                if case .listing(let listing) = message { listing } else { nil }
            }
        }
        for _ in 0..<100 where app.answeredCount == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(app.answeredCount == 1)
        #expect(app.windowMessages.isEmpty, "the answer nobody waits for any more must not move the file browser")
    }

    @Test func anUnconfirmedDeleteIsReportedAsUnknown() async {
        app.files = ["Documents/big": Data()]
        app.isSilent = true

        await #expect(throws: SessionError.deleteUnconfirmed(appName: "Brew", path: "Documents/big")) {
            try await app.removeItem(at: "/Documents/big", timeout: .milliseconds(10))
        }
        let message = SessionError.deleteUnconfirmed(appName: "Brew", path: "Documents/big").localizedDescription
        #expect(message.contains("unknown") && !message.contains("try again"))
        #expect(app.replies.abandonedCount == 1, "its late listing will be dropped")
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
