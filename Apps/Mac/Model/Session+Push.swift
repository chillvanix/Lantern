//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternHost
import LanternKit

/// Sending pushes. Who delivers one depends on the platform (docs/protocol.md §7.6): an
/// iOS Simulator app gets it from `xcrun simctl push`, through the real system path; an
/// Android app delivers it itself when asked with `push.deliver`.
extension Session {
    /// How a push reaches this app.
    enum PushRoute: Equatable {
        /// The app delivers it itself (`push.deliver`): Android.
        case app
        /// `xcrun simctl push`, which works while the app isn't running too (that's how to
        /// test a cold start from a notification tap).
        case simulator(udid: String)
        /// The iOS demo device's stand-in for simctl.
        case demo
    }

    /// How long an app has to confirm a delivery before the push is marked as failed.
    private static let deliveryTimeout: Duration = .seconds(10)

    /// `nil` when Lantern can't send this app a push: an iOS app on a physical device,
    /// which would need APNs.
    var pushRoute: PushRoute? {
        if Self.deliversPushItself(info) { return .app }
        if isDemo { return .demo }
        if let udid = info?.simulatorUDID { return .simulator(udid: udid) }
        return nil
    }

    var canSendPush: Bool { pushRoute != nil }

    /// The payload shape the editor checks against; the same as ``PushStore/format``.
    static func pushFormat(for info: AppInfo?) -> PushPayloadFormat {
        deliversPushItself(info) ? .fcm : .apns
    }

    private static func deliversPushItself(_ info: AppInfo?) -> Bool {
        info?.capabilities?.contains(AppCapability.pushDelivery) == true
    }

    /// Sends a push and keeps it in the Sent list, where its result arrives later; returns
    /// its id, for callers that wait for that result (``PushStore/outcome(of:)``).
    @discardableResult
    func sendPush(_ text: String) -> SentPush.ID {
        let id = push.record(text)
        guard let route = pushRoute else {
            push.finish(id, with: .failed("Lantern can send pushes to Simulator and Android apps only."))
            return id
        }
        let payload: Data
        switch push.format.validate(text) {
        case .failure(let problem):
            push.finish(id, with: .failed(problem.message))
            return id
        case .success(let data):
            payload = data
        }
        switch route {
        case .app:
            askAppToDeliver(text, id: id)
        case .simulator(let udid):
            sendThroughSimctl(payload, to: udid, id: id)
        case .demo:
            demoDevice?.simulatePush(text)
            push.finish(id, with: .delivered(nil))
        }
        return id
    }

    func refreshPushStatus() { send(PushChannel.self, .refresh) }
    func clearDeliveredNotifications() { send(PushChannel.self, .clearDelivered) }

    // MARK: - Routes

    /// The app answers `delivery` with the same id, which ``PushStore`` matches to this push;
    /// then it sends its new `status` by itself.
    private func askAppToDeliver(_ text: String, id: SentPush.ID) {
        guard isDemo || hasLiveLink else {
            return push.finish(id, with: .failed("The app isn't running. Android apps deliver pushes themselves: open it and send again."))
        }
        // The editor's text exactly as typed, so the app sees what the user sees.
        send(PushChannel.self, .deliver(PushDelivery(id: id, payloadJSON: text)))
        Task {
            try? await Task.sleep(for: Self.deliveryTimeout)
            push.expire(id, reason: "The app didn't confirm the delivery.")
        }
    }

    private func sendThroughSimctl(_ payload: Data, to udid: String, id: SentPush.ID) {
        let bundleID = bundleID
        Task {
            do {
                try await SimulatorPush.send(payload, bundleID: bundleID, simulatorUDID: udid)
                push.finish(id, with: .delivered(nil))
                // Give Notification Center a moment, then ask the app what arrived.
                try? await Task.sleep(for: .seconds(1))
                send(PushChannel.self, .refresh)
            } catch {
                push.finish(id, with: .failed(error.localizedDescription))
            }
        }
    }
}
