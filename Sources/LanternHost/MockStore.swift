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

    /// Checks and normalises a rule the way the editor does, then saves it. For callers
    /// without the editor's form (the MCP tools); returns the rule as stored.
    @discardableResult
    func saveChecked(_ rule: MockRule, for bundleID: String) throws -> MockRule {
        if let problem = rule.validationProblem { throw InvalidMockRule(reason: problem) }
        let normalized = rule.normalized()
        save(normalized, for: bundleID)
        return normalized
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

nonisolated struct InvalidMockRule: LocalizedError {
    let reason: String
    var errorDescription: String? { reason }
}

extension MockRule {
    /// What the list shows: the name, or the pattern when there is none.
    var title: String { name.isEmpty ? urlPattern : name }

    /// Statuses a rule may answer with.
    static let validStatusCodes = 100...599

    /// Why the rule can't be saved, in words for the editor and for tools; `nil` when it can.
    var validationProblem: String? {
        if urlPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "The URL pattern is empty." }
        if !Self.validStatusCodes.contains(statusCode) { return "Status must be 100–599." }
        if delay < 0 { return "The delay can't be negative." }
        return nil
    }

    /// The rule as it is saved: pattern and name trimmed, the method in capitals (as the
    /// editor's menu has it; matching ignores case), the delay within limits, and a JSON body
    /// without a type labelled as JSON (it would reach the app as octet-stream).
    func normalized() -> MockRule {
        var rule = self
        rule.urlPattern = urlPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.name = name.trimmingCharacters(in: .whitespaces)
        rule.method = method.map { $0.trimmingCharacters(in: .whitespaces).uppercased() }
        rule.delay = min(max(delay, 0), Self.maximumDelay)
        if rule.headers[name: "Content-Type"] == nil, !body.isEmpty,
           (try? JSONSerialization.jsonObject(with: body, options: .fragmentsAllowed)) != nil {
            rule.headers.append(HTTPHeader(name: "Content-Type", value: "application/json"))
        }
        return rule
    }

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
