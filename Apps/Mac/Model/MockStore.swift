//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import Observation

/// Response mock rules, kept per bundle ID so they apply to every launch of an app and
/// survive restarts of Lantern. Order matters: the app uses the first rule that matches.
///
/// Stored in `~/Library/Application Support/Lantern/mocks.json`.
@MainActor @Observable
final class MockStore {
    private(set) var rulesByApp: [String: [MockRule]] = [:]
    /// The rules of one app changed; the workspace pushes them to its live sessions.
    @ObservationIgnored var onChange: ((_ bundleID: String) -> Void)?
    @ObservationIgnored private let fileURL: URL?

    /// - Parameter fileURL: `nil` keeps the rules in memory only (the demo, previews).
    init(fileURL: URL? = URL.applicationSupportDirectory.appending(path: "Lantern/mocks.json")) {
        self.fileURL = fileURL
        if let fileURL, let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode([String: [MockRule]].self, from: data) {
            rulesByApp = stored
        }
    }

    func rules(for bundleID: String) -> [MockRule] {
        rulesByApp[bundleID] ?? []
    }

    /// Adds the rule, or replaces the one with the same ID where it stands.
    func save(_ rule: MockRule, for bundleID: String) {
        var rules = rules(for: bundleID)
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            rules[index] = rule
        } else {
            rules.append(rule)
        }
        update(bundleID, rules)
    }

    func setEnabled(_ isEnabled: Bool, rule id: MockRule.ID, for bundleID: String) {
        var rules = rules(for: bundleID)
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[index].isEnabled = isEnabled
        update(bundleID, rules)
    }

    func delete(_ ids: Set<MockRule.ID>, for bundleID: String) {
        update(bundleID, rules(for: bundleID).filter { !ids.contains($0.id) })
    }

    func duplicate(_ id: MockRule.ID, for bundleID: String) {
        var rules = rules(for: bundleID)
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        var copy = rules[index]
        copy.id = UUID()
        copy.name = copy.name.isEmpty ? "" : "\(copy.name) copy"
        rules.insert(copy, at: index + 1)
        update(bundleID, rules)
    }

    func move(from source: IndexSet, to destination: Int, for bundleID: String) {
        var rules = rules(for: bundleID)
        rules.move(fromOffsets: source, toOffset: destination)
        update(bundleID, rules)
    }

    func setAllEnabled(_ isEnabled: Bool, for bundleID: String) {
        update(bundleID, rules(for: bundleID).map { rule in
            var rule = rule
            rule.isEnabled = isEnabled
            return rule
        })
    }

    private func update(_ bundleID: String, _ rules: [MockRule]) {
        rulesByApp[bundleID] = rules.isEmpty ? nil : rules
        persist()
        onChange?(bundleID)
    }

    private func persist() {
        guard let fileURL else { return }
        do {
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(rulesByApp).write(to: fileURL, options: .atomic)
        } catch {
            print("Lantern: couldn't save mock rules: \(error)")
        }
    }
}

extension MockRule {
    /// What the list shows: the name, or the pattern when there is none.
    var title: String { name.isEmpty ? urlPattern : name }

    /// A rule that answers like this recorded response did. The body arrives decoded, so
    /// encoding and length headers are dropped (the app computes the length), as are
    /// headers Lantern redacted and its own annotations.
    init(recreating transaction: HTTPTransaction) {
        let skipped: Set<String> = ["content-length", "content-encoding", "transfer-encoding", "connection", "x-lantern-final-url"]
        let headers = transaction.responseHeaders.filter {
            !skipped.contains($0.name.lowercased()) && $0.value != HTTPHeader.redactedValue
        }
        var pattern = transaction.url
        if let components = URLComponents(string: transaction.url), components.query != nil {
            // Without a `?` the rule ignores the query, so `/todos` matches every page.
            var trimmed = components
            trimmed.query = nil
            trimmed.fragment = nil
            pattern = trimmed.string ?? transaction.url
        }
        self.init(
            method: transaction.method,
            urlPattern: pattern,
            statusCode: transaction.statusCode ?? 200,
            headers: headers,
            body: transaction.responseBody?.data ?? Data()
        )
    }
}
