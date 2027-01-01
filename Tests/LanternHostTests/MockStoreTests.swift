//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Testing

@Suite("Mock rule checks")
struct MockRuleCheckTests {
    @Test(arguments: [
        (MockRule(urlPattern: " \n"), "The URL pattern is empty."),
        (MockRule(urlPattern: "*", statusCode: 99), "Status must be 100–599."),
        (MockRule(urlPattern: "*", statusCode: 600), "Status must be 100–599."),
        (MockRule(urlPattern: "*", delay: -1), "The delay can't be negative."),
    ])
    func refusesRulesThatCantWork(rule: MockRule, problem: String) {
        #expect(rule.validationProblem == problem)
    }

    @Test func acceptsAPlainRule() {
        #expect(MockRule(urlPattern: "https://api.test/*", statusCode: 204, delay: 0.5).validationProblem == nil)
    }

    @Test func normalisesLikeTheEditor() {
        let rule = MockRule(name: "  Menu down ", method: " get ", urlPattern: "  https://api.test/menu \n", delay: 600)

        let normalized = rule.normalized()

        #expect(normalized.name == "Menu down")
        #expect(normalized.method == "GET")
        #expect(normalized.urlPattern == "https://api.test/menu")
        #expect(normalized.delay == MockRule.maximumDelay)
        #expect(normalized.id == rule.id)
    }

    @Test(arguments: ["", "  "])
    func aBlankMethodMeansAnyMethod(method: String) {
        let rule = MockRule(method: method, urlPattern: "https://api.test/*").normalized()
        #expect(rule.method == nil)
        #expect(rule.matches(method: "POST", url: "https://api.test/a"))
    }

    @Test func labelsAJSONBodyOnlyWhenNothingElseDoes() {
        let json = MockRule(urlPattern: "*", body: Data(#"{"ok":true}"#.utf8)).normalized()
        #expect(json.headers == [HTTPHeader(name: "Content-Type", value: "application/json")])

        let text = MockRule(urlPattern: "*", body: Data("plain words".utf8)).normalized()
        #expect(text.headers.isEmpty)

        let labelled = MockRule(urlPattern: "*", headers: [HTTPHeader(name: "content-type", value: "text/json")], body: Data("[]".utf8))
        #expect(labelled.normalized().headers == labelled.headers)
    }

    @Test func recreatesARecordedResponse() {
        let transaction = HTTPTransaction(
            url: "https://api.test/todos?page=2#top", method: "GET", state: .completed, statusCode: 404,
            responseHeaders: [
                HTTPHeader(name: "Content-Length", value: "12"),
                HTTPHeader(name: "Set-Cookie", value: HTTPHeader.redactedValue),
                HTTPHeader(name: "X-Request-ID", value: "abc"),
            ]
        )

        let rule = MockRule(recreating: transaction)

        #expect(rule.urlPattern == "https://api.test/todos", "without the query, every page matches")
        #expect(rule.method == "GET" && rule.statusCode == 404)
        #expect(rule.headers == [HTTPHeader(name: "X-Request-ID", value: "abc")])
    }
}

@Suite("Mock store")
@MainActor
struct MockStoreTests {
    private let store = MockStore(fileURL: nil)
    private let app = "coffee.brew"

    @Test func savedRulesAreCheckedAndNormalised() throws {
        let saved = try store.saveChecked([MockRule(method: "post", urlPattern: " https://api.test/order ")], for: app)

        #expect(saved.first?.method == "POST")
        #expect(store.rules(for: app) == saved)
    }

    @Test func savingIsAllOrNothing() throws {
        var first = MockRule(urlPattern: "https://api.test/a")
        let broken = MockRule(urlPattern: "https://api.test/b", statusCode: 42)
        store.save(first, for: app)
        store.save(broken, for: app)
        first.isEnabled = false

        #expect(throws: InvalidMockRule.self) { try store.saveChecked([first, broken], for: app) }

        #expect(store.rules(for: app).allSatisfy { $0.isEnabled }, "the valid rule wasn't changed either")
    }

    /// Regression: rules over the message limit were saved and reported as saved, but the
    /// session skipped sending them, so the app never had them.
    @Test func refusesAListTheAppCouldNotBeSent() throws {
        let small = MockRule(urlPattern: "https://api.test/a", body: Data(count: 1_000))
        try store.saveChecked([small], for: app)
        // Bodies travel as base64, a third larger: this one alone is over the limit.
        let large = MockRule(urlPattern: "https://api.test/b", body: Data(count: WireFrame.maximumHostMessageLength * 3 / 4))

        #expect {
            try store.saveChecked([large], for: app)
        } throws: { error in
            (error as? InvalidMockRule)?.reason.contains("No rule was changed") == true
        }
        #expect(store.rules(for: app) == [small.normalized()])
    }

    @Test func savingReplacesInPlaceAndAppendsNewRules() throws {
        var first = MockRule(urlPattern: "https://api.test/a")
        let second = MockRule(urlPattern: "https://api.test/b")
        store.save(first, for: app)
        store.save(second, for: app)
        first.statusCode = 500
        let third = MockRule(urlPattern: "https://api.test/c")

        try store.saveChecked([first, third], for: app)

        #expect(store.rules(for: app).map(\.id) == [first.id, second.id, third.id])
        #expect(store.rules(for: app).first?.statusCode == 500)
    }

    @Test func reportsEachChangeOnce() throws {
        var changes: [String] = []
        store.onChange = { changes.append($0) }

        try store.saveChecked([MockRule(urlPattern: "a"), MockRule(urlPattern: "b")], for: app)
        store.setAllEnabled(false, for: app)

        #expect(changes == [app, app], "one push of the list to the app per change, not per rule")
    }

    @Test(arguments: [
        // SwiftUI's convention: the destination is an offset in the list before the move.
        (IndexSet([0]), 3, ["b", "c", "a"]),
        (IndexSet([2]), 0, ["c", "a", "b"]),
        (IndexSet([0, 2]), 2, ["b", "a", "c"]),
        (IndexSet([1]), 1, ["a", "b", "c"]),
    ])
    func movesLikeASwiftUIList(source: IndexSet, destination: Int, expected: [String]) {
        for pattern in ["a", "b", "c"] { store.save(MockRule(urlPattern: pattern), for: app) }

        store.move(from: source, to: destination, for: app)

        #expect(store.rules(for: app).map(\.urlPattern) == expected)
    }

    @Test func deletingTheLastRuleForgetsTheApp() {
        let rule = MockRule(urlPattern: "*")
        store.save(rule, for: app)

        store.delete([rule.id], for: app)

        #expect(store.rulesByApp[app] == nil)
    }

    @Test func rulesSurviveARestart() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "lantern-mocks-\(UUID().uuidString)/mocks.json")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let rule = MockRule(name: "Down", urlPattern: "https://api.test/*", statusCode: 503, body: Data("{}".utf8), delay: 2)

        MockStore(fileURL: file).save(rule, for: app)

        #expect(MockStore(fileURL: file).rules(for: app) == [rule])
    }
}

@Suite("Mock rules on disk")
@MainActor
struct MockStorageTests {
    private let file: URL

    init() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LanternMocks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        file = folder.appending(path: "mocks.json")
    }

    private var copy: URL { file.deletingLastPathComponent().appending(path: "mocks.unreadable.json") }

    @Test func rulesSurviveARestart() {
        let store = MockStore(fileURL: file)
        store.save(MockRule(urlPattern: "a"), for: "coffee.brew")
        #expect(MockStore(fileURL: file).rules(for: "coffee.brew").map(\.urlPattern) == ["a"])
        #expect(store.storageProblem == nil)
    }

    /// Regression: a file with one slip in it was taken for empty, and the next save wiped it.
    @Test func aBrokenFileIsKeptAside() throws {
        try Data("{ not json".utf8).write(to: file)
        let store = MockStore(fileURL: file)
        #expect(store.storageProblem?.contains("mocks.unreadable.json") == true)
        store.save(MockRule(urlPattern: "new"), for: "coffee.brew")
        #expect(try String(contentsOf: copy, encoding: .utf8) == "{ not json")
        #expect(MockStore(fileURL: file).rules(for: "coffee.brew").count == 1)
    }

    @Test func oneUnreadableRuleDoesNotTakeTheOthers() throws {
        MockStore(fileURL: file).save(MockRule(urlPattern: "good"), for: "coffee.brew")
        var stored = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: [[String: Any]]])
        stored["coffee.brew"]?.append(["urlPattern": 7])
        try JSONSerialization.data(withJSONObject: stored).write(to: file)

        let store = MockStore(fileURL: file)
        #expect(store.rules(for: "coffee.brew").map(\.urlPattern) == ["good"])
        #expect(FileManager.default.fileExists(atPath: copy.path))
    }

    @Test func twoCopiesOfLanternKeepEachOthersRules() {
        let first = MockStore(fileURL: file), second = MockStore(fileURL: file)
        first.save(MockRule(urlPattern: "a"), for: "app.one")
        second.save(MockRule(urlPattern: "b"), for: "app.two")
        #expect(Set(MockStore(fileURL: file).rulesByApp.keys) == ["app.one", "app.two"])
    }

    @Test func aFailedSaveIsReported() throws {
        let blocked = file.deletingLastPathComponent().appending(path: "file")
        try Data().write(to: blocked)
        let store = MockStore(fileURL: blocked.appending(path: "mocks.json")) // its folder is a file
        store.save(MockRule(urlPattern: "a"), for: "coffee.brew")
        #expect(store.storageProblem?.contains("couldn't be saved") == true)
        #expect(store.rules(for: "coffee.brew").count == 1)
    }
}
