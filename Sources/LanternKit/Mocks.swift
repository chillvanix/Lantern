//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// A canned response the app gets instead of going to the network, like Charles's Map Local.
///
/// The host owns the rules and sends the whole list (`NetworkChannel.HostMessage.setMocks`)
/// whenever it changes and on every connect. The app applies the first enabled rule that
/// matches a request it intercepts.
public struct MockRule: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var isEnabled: Bool
    /// What the host shows in its list; optional, the pattern stands in for it.
    public var name: String
    /// `nil` matches any method.
    public var method: String?
    /// A URL with `*` as a wildcard for any run of characters, e.g.
    /// `https://api.example.com/users/*`. Without a `?` the request's query string is
    /// ignored, so `…/todos` also matches `…/todos?page=2`. Case-insensitive.
    public var urlPattern: String
    public var statusCode: Int
    public var headers: [HTTPHeader]
    public var body: Data
    /// Seconds to wait before answering, to try out loading states.
    public var delay: TimeInterval

    /// Longest delay a rule may ask for; a typo shouldn't hang a request for an hour.
    public static let maximumDelay: TimeInterval = 60

    public init(
        id: UUID = UUID(), isEnabled: Bool = true, name: String = "", method: String? = nil,
        urlPattern: String, statusCode: Int = 200, headers: [HTTPHeader] = [], body: Data = Data(),
        delay: TimeInterval = 0
    ) {
        self.id = id
        self.isEnabled = isEnabled
        self.name = name
        self.method = method
        self.urlPattern = urlPattern
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
        self.delay = delay
    }

    public func matches(method requestMethod: String, url: String) -> Bool {
        guard isEnabled else { return false }
        if let method, method.caseInsensitiveCompare(requestMethod) != .orderedSame { return false }
        let pattern = urlPattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pattern.isEmpty else { return false }
        var candidate = Substring(url)
        if let fragment = candidate.firstIndex(of: "#") { candidate = candidate[..<fragment] }
        if !pattern.contains("?"), let query = candidate.firstIndex(of: "?") { candidate = candidate[..<query] }
        return Self.glob(Array(pattern.lowercased().unicodeScalars), matches: Array(candidate.lowercased().unicodeScalars))
    }

    /// `*` matches any run of characters (including none); everything else matches itself.
    /// Greedy with one backtrack point, so linear-ish rather than exponential.
    static func glob(_ pattern: [Unicode.Scalar], matches text: [Unicode.Scalar]) -> Bool {
        var next = 0, position = 0
        var star: Int?, resume = 0
        while position < text.count {
            if next < pattern.count, pattern[next] == "*" {
                star = next
                resume = position
                next += 1
            } else if next < pattern.count, pattern[next] == text[position] {
                next += 1
                position += 1
            } else if let star {
                next = star + 1
                resume += 1
                position = resume
            } else {
                return false
            }
        }
        while next < pattern.count, pattern[next] == "*" { next += 1 }
        return next == pattern.count
    }
}

public extension [MockRule] {
    /// The first enabled rule for this request, in list order.
    func firstMatch(method: String, url: String) -> MockRule? {
        first { $0.matches(method: method, url: url) }
    }
}

/// Things an app can do beyond the plugins it lists, for hosts to check before offering them.
public enum AppCapability {
    /// Understands `NetworkChannel.HostMessage.setMocks`.
    public static let responseMocks = "network.mocks"
}
