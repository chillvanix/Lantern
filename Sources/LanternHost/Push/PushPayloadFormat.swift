//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// The shape of the payload the push editor sends, which depends on who delivers it:
///
/// - ``apns``: an APNs payload, handed to `xcrun simctl push` for a Simulator app.
/// - ``fcm``: a Firebase Cloud Messaging `message` without a target, sent to an Android app
///   in `push.deliver`, which delivers it itself (docs/protocol.md §7.6, §10.5).
public enum PushPayloadFormat: Sendable, Hashable {
    case apns
    case fcm

    public struct Problem: Error, Equatable, CustomStringConvertible {
        public let message: String
        public var description: String { message }
    }

    /// APNs refuses larger regular pushes, and FCM larger messages; neither Simulator nor the
    /// Android SDK enforce it, so the editor warns.
    public static let maximumPayloadSize = 4_096

    /// The members of an FCM `message` the Android SDK reads. Targets (`token`, `topic`,
    /// `condition`) make no sense here: the app being inspected is the target.
    static let fcmMembers: Set<String> = ["notification", "data", "android"]

    /// The payload's bytes, exactly as typed, if it has this format's shape.
    public func validate(_ text: String) -> Result<Data, Problem> {
        let data = Data(text.utf8)
        guard let parsed = try? JSONSerialization.jsonObject(with: data) else { return .failure(Problem(message: "Not valid JSON")) }
        guard let object = parsed as? [String: Any] else { return .failure(Problem(message: "The payload must be a JSON object")) }
        let problem = switch self {
        case .apns: Self.apnsProblem(in: object)
        case .fcm: Self.fcmProblem(in: object)
        }
        return problem.map { .failure(Problem(message: $0)) } ?? .success(data)
    }

    /// A one-line description for the list of sent pushes: the title, else the body, else
    /// what kind of push it is.
    public func summary(of text: String) -> String {
        guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else { return "Push" }
        switch self {
        case .apns:
            guard let aps = object["aps"] as? [String: Any] else { return "Push" }
            if let alert = aps["alert"] as? [String: Any] {
                return (alert["title"] as? String) ?? (alert["body"] as? String) ?? "Alert"
            }
            if let alert = aps["alert"] as? String { return alert }
            if aps["content-available"] != nil { return "Silent push" }
            if let badge = aps["badge"] { return "Badge \(badge)" }
            return "Push"
        case .fcm:
            if let notification = object["notification"] as? [String: Any],
               let text = (notification["title"] as? String) ?? (notification["body"] as? String) {
                return text
            }
            return (object["data"] as? [String: Any])?.isEmpty == false ? "Data message" : "Push"
        }
    }

    // MARK: - Checks

    private static func apnsProblem(in payload: [String: Any]) -> String? {
        payload["aps"] is [String: Any] ? nil : "Missing the \"aps\" dictionary"
    }

    private static func fcmProblem(in message: [String: Any]) -> String? {
        if message["aps"] != nil {
            return "\"aps\" is for Apple devices; Android takes FCM's notification, data and android"
        }
        if let unknown = message.keys.sorted().first(where: { !fcmMembers.contains($0) }) {
            return "Unknown member \"\(unknown)\": use notification, data and android"
        }
        for member in fcmMembers where message[member] != nil && !(message[member] is [String: Any]) {
            return "\"\(member)\" must be an object"
        }
        if let data = message["data"] as? [String: Any],
           let key = data.keys.sorted().first(where: { !(data[$0] is String) }) {
            return "FCM data values must be strings: \"\(key)\" isn't"
        }
        if message["notification"] == nil && (message["data"] as? [String: Any])?.isEmpty != false {
            return "Add a notification or some data"
        }
        return nil
    }
}
