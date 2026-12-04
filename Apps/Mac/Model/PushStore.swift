//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit
import Observation

struct SentPush: Identifiable, Hashable {
    enum Result: Hashable {
        case sending
        /// With what the app did with it, when it says (Android: handed to Firebase or shown).
        case delivered(String?)
        case failed(String)
    }

    let id = UUID()
    let date: Date
    let payload: String
    /// The alert title (or body, or what kind of push it is) for list rows.
    let summary: String
    var result: Result
}

@MainActor @Observable
final class PushStore {
    /// What the app's push payloads look like; decides the templates and the checks.
    let format: PushPayloadFormat
    private(set) var status: PushStatus?
    private(set) var sent: [SentPush] = []

    /// Editor text, remembered per app across launches.
    var draft: String {
        didSet { UserDefaults.standard.set(draft, forKey: draftKey) }
    }

    @ObservationIgnored private var draftKey = "push.draft"

    init(format: PushPayloadFormat = .apns) {
        self.format = format
        draft = PushTemplate.all(for: format)[0].payload.prettyJSON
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
            case .messagingService(let className):
                finish(result.id, with: .delivered("Handed to \(className.split(separator: ".").last ?? Substring(className))"))
            case .localNotification(let notificationID):
                finish(result.id, with: .delivered("Shown as notification \(notificationID)"))
            case .failed(let reason):
                finish(result.id, with: .failed(reason))
            }
        }
    }

    func record(_ payload: String) -> SentPush.ID {
        let push = SentPush(date: .now, payload: payload, summary: format.summary(of: payload), result: .sending)
        sent.insert(push, at: 0)
        if sent.count > 100 { sent.removeLast() }
        return push.id
    }

    func finish(_ id: SentPush.ID, with result: SentPush.Result) {
        guard let index = sent.firstIndex(where: { $0.id == id }) else { return }
        sent[index].result = result
    }

    /// Fails a push that is still waiting for the app's answer; one already answered stays as it is.
    func expire(_ id: SentPush.ID, reason: String) {
        guard let push = sent.first(where: { $0.id == id }), push.result == .sending else { return }
        finish(id, with: .failed(reason))
    }
}

extension String {
    /// Reformats JSON with two-space indentation, keeping key order; returns self if invalid.
    var prettyJSON: String {
        guard let data = data(using: .utf8), JSONHighlighter.isJSON(data) else { return self }
        return String(JSONHighlighter.highlight(data).characters)
    }
}
