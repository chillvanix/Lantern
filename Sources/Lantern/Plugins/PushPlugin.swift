//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation
import LanternKit
import UserNotifications
#if canImport(UIKit)
import UIKit
#endif

/// Reports notification permission and what's in Notification Center, so the host can
/// see whether a push it just sent actually arrived.
actor PushPlugin: DevicePlugin {
    nonisolated let id = PluginID.push
    private var hub: Hub?

    func activate(_ hub: Hub) { self.hub = hub }
    func deactivate() { hub = nil }

    func peerDidConnect(_ peer: PeerID) async {
        await hub?.send(PushChannel.self, .status(await Self.currentStatus()), to: peer)
    }

    func receive(_ envelope: Envelope, from peer: PeerID) async {
        guard let message = try? envelope.hostMessage(of: PushChannel.self) else { return }
        switch message {
        case .refresh:
            break
        case .clearDelivered:
            #if !os(tvOS) // tvOS has no Notification Center, only badges.
            UNUserNotificationCenter.current().removeAllDeliveredNotifications()
            try? await Task.sleep(for: .milliseconds(200))
            #endif
        case .deliver(let delivery):
            // Hosts send this only to apps listing `AppCapability.pushDelivery`; Apple apps
            // get their pushes from the host (`simctl push`). Say so rather than stay silent.
            let reason = "This app gets pushes from the host (simctl push); it doesn't deliver them itself."
            await hub?.send(PushChannel.self, .delivery(PushDeliveryResult(id: delivery.id, outcome: .failed(reason: reason))), to: peer)
        }
        await hub?.send(PushChannel.self, .status(await Self.currentStatus()))
    }

    @MainActor
    static func currentStatus() async -> PushStatus {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        #if os(tvOS)
        let delivered: [DeliveredNotification] = []
        let (alerts, sounds) = (false, false)
        #else
        let delivered = await center.deliveredNotifications()
            .sorted { $0.date > $1.date }
            .prefix(50)
            .map(DeliveredNotification.init)
        let (alerts, sounds) = (settings.alertSetting == .enabled, settings.soundSetting == .enabled)
        #endif
        #if canImport(UIKit)
        let registered = UIApplication.shared.isRegisteredForRemoteNotifications
        #else
        let registered = false
        #endif
        return PushStatus(
            authorization: PushStatus.Authorization(settings.authorizationStatus),
            alertsEnabled: alerts,
            badgesEnabled: settings.badgeSetting == .enabled,
            soundsEnabled: sounds,
            isRegisteredForRemoteNotifications: registered,
            delivered: Array(delivered)
        )
    }
}

private extension PushStatus.Authorization {
    init(_ status: UNAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        case .authorized: self = .authorized
        case .provisional: self = .provisional
        #if os(iOS)
        case .ephemeral: self = .ephemeral
        #endif
        @unknown default: self = .unknown
        }
    }
}

#if !os(tvOS)
private extension DeliveredNotification {
    init(_ notification: UNNotification) {
        let content = notification.request.content
        let userInfo = content.userInfo as? [String: Any] ?? [:]
        let json = JSONSerialization.isValidJSONObject(userInfo)
            ? (try? JSONSerialization.data(withJSONObject: userInfo, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) }
            : nil
        self.init(
            id: notification.request.identifier,
            date: notification.date,
            title: content.title,
            subtitle: content.subtitle,
            body: content.body,
            categoryIdentifier: content.categoryIdentifier,
            threadIdentifier: content.threadIdentifier,
            userInfoJSON: json,
            isRemote: notification.request.trigger is UNPushNotificationTrigger
        )
    }
}
#endif
