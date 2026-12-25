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
public final class MockStore {
    public private(set) var rulesByApp: [String: [MockRule]] = [:]
    /// The rules of one app changed; the workspace pushes them to its live sessions.
    @ObservationIgnored public var onChange: ((_ bundleID: String) -> Void)?
    /// Why the rules on disk aren't what they should be, in words for the window.
    public private(set) var storageProblem: String?
    @ObservationIgnored private let fileURL: URL?

    /// - Parameter fileURL: `nil` keeps the rules in memory only (the demo, previews).
    public init(fileURL: URL? = URL.applicationSupportDirectory.appending(path: "Lantern/mocks.json")) {
        self.fileURL = fileURL
        guard let fileURL, let data = try? Data(contentsOf: fileURL) else { return }
        let stored = StoredRules(data)
        rulesByApp = stored.rules
        if !stored.isComplete { setAside(data, from: fileURL) }
    }

    /// Keeps a copy of a file that couldn't be read in full: the next save replaces it.
    private func setAside(_ data: Data, from fileURL: URL) {
        let copy = fileURL.deletingPathExtension().appendingPathExtension("unreadable.json")
        do {
            try data.write(to: copy, options: .atomic)
            storageProblem = "Some saved mock rules couldn't be read. The file as it was is kept in \(copy.path)."
        } catch {
            storageProblem = "Some saved mock rules couldn't be read, nor copied aside: \(error.localizedDescription)"
        }
    }

    public func dismissStorageProblem() {
        storageProblem = nil
    }

    public func rules(for bundleID: String) -> [MockRule] {
        rulesByApp[bundleID] ?? []
    }

    /// Checks and normalises rules the way the editor does, then saves them. For callers
    /// without the editor's form (the MCP tools); returns the rules as stored.
    ///
    /// All or nothing: every rule is checked before any is saved, so a rule that fails
    /// (one saved by an older Lantern before these checks, say) leaves the list as it was.
    /// So is a list the app couldn't be sent: the app gets an app's whole list in one message,
    /// which has a size limit, and a list over it would be saved but never reach the app.
    @discardableResult
    public func saveChecked(_ rules: [MockRule], for bundleID: String) throws -> [MockRule] {
        for rule in rules {
            if let problem = rule.validationProblem {
                throw InvalidMockRule(reason: rules.count == 1 ? problem : "Rule \(rule.id.uuidString): \(problem) No rule was changed.")
            }
        }
        let normalized = rules.map { $0.normalized() }
        let merged = Self.merging(normalized, into: self.rules(for: bundleID))
        do {
            _ = try Envelope(checked: NetworkChannel.self, host: .setMocks(merged))
        } catch SessionError.tooLarge(let limit) {
            let size = ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)
            throw InvalidMockRule(
                reason: "With this change the app's rules and their bodies would be over the \(size) the app accepts at once. "
                    + "No rule was changed; shorten or remove a large body."
            )
        }
        update(bundleID, merged)
        return normalized
    }

    /// Adds the rule, or replaces the one with the same ID where it stands.
    public func save(_ rule: MockRule, for bundleID: String) {
        update(bundleID, Self.merging([rule], into: rules(for: bundleID)))
    }

    public func setEnabled(_ isEnabled: Bool, rule id: MockRule.ID, for bundleID: String) {
        var rules = rules(for: bundleID)
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        rules[index].isEnabled = isEnabled
        update(bundleID, rules)
    }

    public func delete(_ ids: Set<MockRule.ID>, for bundleID: String) {
        update(bundleID, rules(for: bundleID).filter { !ids.contains($0.id) })
    }

    public func duplicate(_ id: MockRule.ID, for bundleID: String) {
        var rules = rules(for: bundleID)
        guard let index = rules.firstIndex(where: { $0.id == id }) else { return }
        var copy = rules[index]
        copy.id = UUID()
        copy.name = copy.name.isEmpty ? "" : "\(copy.name) copy"
        rules.insert(copy, at: index + 1)
        update(bundleID, rules)
    }

    /// Moves rules the way a SwiftUI list reorders: `destination` is an offset in the list
    /// before the move (SwiftUI's `move(fromOffsets:toOffset:)`, which this module can't use).
    public func move(from source: IndexSet, to destination: Int, for bundleID: String) {
        let rules = rules(for: bundleID)
        let moving = source.map { rules[$0] }
        var remaining = rules.enumerated().filter { !source.contains($0.offset) }.map(\.element)
        remaining.insert(contentsOf: moving, at: destination - source.count(in: 0..<destination))
        update(bundleID, remaining)
    }

    public func setAllEnabled(_ isEnabled: Bool, for bundleID: String) {
        update(bundleID, rules(for: bundleID).map { rule in
            var rule = rule
            rule.isEnabled = isEnabled
            return rule
        })
    }

    /// `rules` with each of `changed` replacing the rule with its ID, or appended.
    private static func merging(_ changed: [MockRule], into rules: [MockRule]) -> [MockRule] {
        var merged = rules
        for rule in changed {
            if let index = merged.firstIndex(where: { $0.id == rule.id }) {
                merged[index] = rule
            } else {
                merged.append(rule)
            }
        }
        return merged
    }

    private func update(_ bundleID: String, _ rules: [MockRule]) {
        rulesByApp[bundleID] = rules.isEmpty ? nil : rules
        persist(bundleID)
        onChange?(bundleID)
    }

    /// Writes one app's rules into the file as it is now, so that a second copy of Lantern
    /// running next to this one doesn't lose the rules it saved for other apps.
    private func persist(_ bundleID: String) {
        guard let fileURL else { return }
        do {
            if let data = try? Data(contentsOf: fileURL) {
                let stored = StoredRules(data)
                if stored.isComplete {
                    var merged = stored.rules
                    merged[bundleID] = rulesByApp[bundleID]
                    rulesByApp = merged
                }
            }
            try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(rulesByApp).write(to: fileURL, options: .atomic)
        } catch {
            storageProblem = "Your mock rules work now but couldn't be saved, so they'll be gone when Lantern quits: \(error.localizedDescription)"
        }
    }
}

/// `mocks.json` read rule by rule: one that can't be read (a field a newer Lantern added, a slip
/// while editing by hand) doesn't take the others with it.
private struct StoredRules {
    private(set) var rules: [String: [MockRule]] = [:]
    /// Whether everything in the file was understood.
    private(set) var isComplete = true

    private struct Entry: Decodable {
        let rule: MockRule?
        init(from decoder: Decoder) { rule = try? MockRule(from: decoder) }
    }

    init(_ data: Data) {
        guard let stored = try? JSONDecoder().decode([String: [Entry]].self, from: data) else {
            isComplete = false
            return
        }
        for (bundleID, entries) in stored {
            rules[bundleID] = entries.compactMap(\.rule)
            if rules[bundleID]?.count != entries.count { isComplete = false }
        }
    }
}

/// A rule that can't be saved, with the reason in words for the editor and for tools.
public struct InvalidMockRule: LocalizedError {
    public let reason: String
    public var errorDescription: String? { reason }
}

extension MockRule {
    /// What the list shows: the name, or the pattern when there is none.
    public var title: String { name.isEmpty ? urlPattern : name }

    /// Statuses a rule may answer with.
    public static let validStatusCodes = 100...599

    /// Why the rule can't be saved, in words for the editor and for tools; `nil` when it can.
    public var validationProblem: String? {
        if urlPattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "The URL pattern is empty." }
        if !Self.validStatusCodes.contains(statusCode) { return "Status must be 100–599." }
        if delay < 0 { return "The delay can't be negative." }
        return nil
    }

    /// The rule as it is saved: pattern and name trimmed, the method in capitals (as the
    /// editor's menu has it; matching ignores case) or `nil` (any) when blank, the delay within
    /// limits, and a JSON body without a type labelled as JSON (it would reach the app as
    /// octet-stream).
    public func normalized() -> MockRule {
        var rule = self
        rule.urlPattern = urlPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        rule.name = name.trimmingCharacters(in: .whitespaces)
        // A blank method matches no request at all; what was meant is any.
        let method = method?.trimmingCharacters(in: .whitespaces).uppercased()
        rule.method = method?.isEmpty == false ? method : nil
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
    public init(recreating transaction: HTTPTransaction) {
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
