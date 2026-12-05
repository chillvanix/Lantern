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
    /// Callers waiting for a sent push to be answered (``outcome(of:)``).
    @ObservationIgnored private var outcomeWaiters: [SentPush.ID: [CheckedContinuation<SentPush.Result, Never>]] = [:]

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
        if sent.count > 100 {
            let dropped = sent.removeLast()
            resumeWaiters(for: dropped.id, with: .failed("Dropped from the Sent list before it was answered."))
        }
        return push.id
    }

    func finish(_ id: SentPush.ID, with result: SentPush.Result) {
        guard let index = sent.firstIndex(where: { $0.id == id }) else { return }
        sent[index].result = result
        resumeWaiters(for: id, with: result)
    }

    /// How a sent push ended, once it has: at once for one already answered, otherwise when
    /// ``finish(_:with:)`` or ``expire(_:reason:)`` settles it. Every route settles its push
    /// (an app that never confirms is expired), so the wait is bounded.
    func outcome(of id: SentPush.ID) async -> SentPush.Result {
        guard let push = sent.first(where: { $0.id == id }) else {
            return .failed("Lantern has no record of that push.")
        }
        guard push.result == .sending else { return push.result }
        return await withCheckedContinuation { continuation in
            outcomeWaiters[id, default: []].append(continuation)
        }
    }

    /// How many callers wait in ``outcome(of:)``; for tests.
    var outcomeWaiterCount: Int { outcomeWaiters.values.reduce(0) { $0 + $1.count } }

    private func resumeWaiters(for id: SentPush.ID, with result: SentPush.Result) {
        guard result != .sending else { return }
        for waiter in outcomeWaiters.removeValue(forKey: id) ?? [] {
            waiter.resume(returning: result)
        }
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
