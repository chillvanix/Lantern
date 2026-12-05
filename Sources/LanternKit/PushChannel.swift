//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import Foundation

/// Notification state inside the app, and delivery where the host can't deliver itself.
///
/// For a Simulator app the host sends a push with `simctl push` and this channel only
/// reports what the app allows and what actually arrived. Android has no such tool, so an
/// app listing ``AppCapability/pushDelivery`` delivers the payload it is given itself.
public enum PushChannel: Channel {
    public static let id = PluginID.push

    public enum HostMessage: Codable, Sendable {
        case refresh
        /// Removes everything from Notification Center for this app.
        case clearDelivered
        /// Only for apps that list ``AppCapability/pushDelivery``. Answered with `delivery`,
        /// then `status`.
        case deliver(PushDelivery)
    }

    public enum DeviceMessage: Codable, Sendable {
        case status(PushStatus)
        case delivery(PushDeliveryResult)
    }
}

/// A push for the app to deliver to itself.
public struct PushDelivery: Codable, Sendable, Hashable, Identifiable {
    /// Chosen by the host; the result carries it back.
    public var id: UUID
    /// A JSON object in the shape of an FCM HTTP v1 `message`, without `token`/`topic`:
    /// `{"notification": {"title", "body", "image"}, "data": {String: String},
    /// "android": {"priority", "collapse_key", "notification": {"channel_id", …}}}`.
    /// Kept as text, so the host's editor content arrives exactly as typed.
    public var payloadJSON: String

    public init(id: UUID = UUID(), payloadJSON: String) {
        self.id = id
        self.payloadJSON = payloadJSON
    }
}

public struct PushDeliveryResult: Codable, Sendable, Hashable, Identifiable {
    public enum Outcome: Codable, Sendable, Hashable {
        /// Passed to the app's `FirebaseMessagingService.onMessageReceived`, as Firebase
        /// would for a message arriving while the app runs.
        case messagingService(className: String)
        /// The app has no messaging service: shown as a notification on its behalf.
        case localNotification(notificationID: String)
        case failed(reason: String)
    }

    /// The ``PushDelivery/id`` this answers.
    public var id: UUID
    public var outcome: Outcome

    public init(id: UUID, outcome: Outcome) {
        self.id = id
        self.outcome = outcome
    }
}

public struct PushStatus: Codable, Sendable, Hashable {
    public enum Authorization: String, Codable, Sendable {
        case notDetermined, denied, authorized, provisional, ephemeral, unknown

        public var title: String {
            switch self {
            case .notDetermined: "Not asked yet"
            case .denied: "Denied"
            case .authorized: "Allowed"
            case .provisional: "Provisional"
            case .ephemeral: "Ephemeral"
            case .unknown: "Unknown"
            }
        }
    }

    public var authorization: Authorization
    public var alertsEnabled: Bool
    public var badgesEnabled: Bool
    public var soundsEnabled: Bool
    public var isRegisteredForRemoteNotifications: Bool
    /// What is in Notification Center right now, newest first.
    public var delivered: [DeliveredNotification]
    /// Android's `POST_NOTIFICATIONS` runtime permission; `nil` on Apple platforms.
    public var notificationPermission: NotificationPermission?

    public init(
        authorization: Authorization, alertsEnabled: Bool, badgesEnabled: Bool, soundsEnabled: Bool,
        isRegisteredForRemoteNotifications: Bool, delivered: [DeliveredNotification],
        notificationPermission: NotificationPermission? = nil
    ) {
        self.authorization = authorization
        self.alertsEnabled = alertsEnabled
        self.badgesEnabled = badgesEnabled
        self.soundsEnabled = soundsEnabled
        self.isRegisteredForRemoteNotifications = isRegisteredForRemoteNotifications
        self.delivered = delivered
        self.notificationPermission = notificationPermission
    }
}

/// The state of Android's `POST_NOTIFICATIONS` permission, as far as an app can know it.
///
/// Android doesn't tell an app whether a permission it doesn't hold was never asked for
/// or refused for good: both look the same (no rationale to show). This type keeps that
/// ambiguity rather than guessing; ``PushStatus/authorization`` summarises it.
public enum NotificationPermission: String, Codable, Sendable {
    /// Before Android 13 there is no runtime permission: notifications are on unless the
    /// user turned them off in Settings.
    case notRequired
    case granted
    /// Refused once; the app may ask again (`shouldShowRequestPermissionRationale`).
    case deniedCanAskAgain
    /// Not granted, and no rationale to show: never asked, or refused for good.
    case notGranted

    public var title: String {
        switch self {
        case .notRequired: "Not required (before Android 13)"
        case .granted: "Granted"
        case .deniedCanAskAgain: "Denied, can ask again"
        case .notGranted: "Not granted"
        }
    }
}

public struct DeliveredNotification: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var date: Date
    public var title: String
    public var subtitle: String
    public var body: String
    public var categoryIdentifier: String
    public var threadIdentifier: String
    /// `userInfo` as JSON (the whole push payload for remote notifications).
    public var userInfoJSON: String?
    public var isRemote: Bool
    /// The Android notification channel it was posted to; `nil` on Apple platforms.
    public var channelID: String?

    public init(
        id: String, date: Date, title: String, subtitle: String, body: String, categoryIdentifier: String,
        threadIdentifier: String, userInfoJSON: String?, isRemote: Bool, channelID: String? = nil
    ) {
        self.id = id
        self.date = date
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.categoryIdentifier = categoryIdentifier
        self.threadIdentifier = threadIdentifier
        self.userInfoJSON = userInfoJSON
        self.isRemote = isRemote
        self.channelID = channelID
    }
}
