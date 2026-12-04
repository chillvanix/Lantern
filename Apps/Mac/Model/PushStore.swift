//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import Observation

struct PushTemplate: Identifiable, Hashable {
    let id: String
    let title: String
    let symbol: String
    let note: String
    let payload: String

    static let all: [PushTemplate] = [
        PushTemplate(
            id: "alert", title: "Alert", symbol: "bell",
            note: "A plain banner with title and body.",
            payload: #"{"aps":{"alert":{"title":"Your order is ready","body":"Flat White ×2 is waiting at the counter."},"sound":"default"}}"#
        ),
        PushTemplate(
            id: "badge", title: "Badge Only", symbol: "app.badge",
            note: "Sets the app icon badge without showing anything.",
            payload: #"{"aps":{"badge":3}}"#
        ),
        PushTemplate(
            id: "deeplink", title: "Deep Link", symbol: "link",
            note: "Custom keys next to \"aps\" reach your didReceive handler in userInfo.",
            payload: #"{"aps":{"alert":{"title":"Order #51K2M","body":"Tap to track your courier."}},"deeplink":"brew://orders/ord_51k2m","orderId":"ord_51k2m"}"#
        ),
        PushTemplate(
            id: "silent", title: "Silent (Background)", symbol: "moon",
            note: "content-available wakes the app in the background. Simulator delivery of silent pushes is unreliable; verify on a device.",
            payload: #"{"aps":{"content-available":1},"sync":"orders"}"#
        ),
        PushTemplate(
            id: "actions", title: "With Actions", symbol: "hand.tap",
            note: "The category must be registered by the app with UNUserNotificationCenter.setNotificationCategories.",
            payload: #"{"aps":{"alert":{"title":"Rate your coffee","body":"How was the Flat White?"},"category":"RATE_ORDER"}}"#
        ),
        PushTemplate(
            id: "rich", title: "Rich (Service Extension)", symbol: "photo",
            note: "mutable-content runs your Notification Service Extension — on a device. Simulators show the original content.",
            payload: #"{"aps":{"alert":{"title":"New seasonal drink","body":"Pumpkin spice is back."},"mutable-content":1},"#
                + #""image":"https://picsum.photos/seed/brew/600/400"}"#
        ),
        PushTemplate(
            id: "time-sensitive", title: "Time Sensitive", symbol: "clock.badge.exclamationmark",
            note: "Breaks through Focus if the app has the Time Sensitive capability.",
            payload: #"{"aps":{"alert":{"title":"Courier is outside","body":"Your order is at the door."},"#
                + #""interruption-level":"time-sensitive","sound":"default"}}"#
        ),
        PushTemplate(
            id: "thread", title: "Grouped Thread", symbol: "square.stack",
            note: "Notifications with the same thread-id are grouped together.",
            payload: #"{"aps":{"alert":{"title":"Olena","body":"Your cortado is on its way ☕️"},"thread-id":"chat-olena"}}"#
        ),
    ]
}

struct SentPush: Identifiable, Hashable {
    enum Result: Hashable {
        case sending
        case delivered
        case failed(String)
    }

    let id = UUID()
    let date: Date
    let payload: String
    var result: Result

    /// The alert title (or body, or a description of the push type) for list rows.
    var summary: String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any],
              let aps = object["aps"] as? [String: Any] else { return "Push" }
        if let alert = aps["alert"] as? [String: Any] {
            return (alert["title"] as? String) ?? (alert["body"] as? String) ?? "Alert"
        }
        if let alert = aps["alert"] as? String { return alert }
        if aps["content-available"] != nil { return "Silent push" }
        if let badge = aps["badge"] { return "Badge \(badge)" }
        return "Push"
    }
}

@MainActor @Observable
final class PushStore {
    private(set) var status: PushStatus?
    private(set) var sent: [SentPush] = []

    /// Editor text, remembered per app across launches.
    var draft: String {
        didSet { UserDefaults.standard.set(draft, forKey: draftKey) }
    }

    @ObservationIgnored private var draftKey = "push.draft"

    init() {
        draft = PushTemplate.all[0].payload.prettyJSON
    }

    func restoreDraft(for bundleID: String) {
        draftKey = "push.draft.\(bundleID)"
        if let saved = UserDefaults.standard.string(forKey: draftKey) {
            draft = saved
        }
    }

    func apply(_ message: PushChannel.DeviceMessage) {
        switch message {
        case .status(let status):
            self.status = status
        case .delivery(let result):
            // The app delivered a push it was sent with `deliver`; its id is the sent push's.
            switch result.outcome {
            case .messagingService, .localNotification: finish(result.id, with: .delivered)
            case .failed(let reason): finish(result.id, with: .failed(reason))
            }
        }
    }

    func record(_ payload: String) -> SentPush.ID {
        let push = SentPush(date: .now, payload: payload, result: .sending)
        sent.insert(push, at: 0)
        if sent.count > 100 { sent.removeLast() }
        return push.id
    }

    func finish(_ id: SentPush.ID, with result: SentPush.Result) {
        guard let index = sent.firstIndex(where: { $0.id == id }) else { return }
        sent[index].result = result
    }
}

extension String {
    /// Reformats JSON with two-space indentation, keeping key order; returns self if invalid.
    var prettyJSON: String {
        guard let data = data(using: .utf8), JSONHighlighter.isJSON(data) else { return self }
        return String(JSONHighlighter.highlight(data).characters)
    }
}
