//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

import LanternHost

/// A ready-made payload for the push editor, with a note on what it shows off.
struct PushTemplate: Identifiable, Hashable {
    let id: String
    let title: String
    let symbol: String
    let note: String
    let payload: String

    /// The templates in the payload format the app takes.
    static func all(for format: PushPayloadFormat) -> [PushTemplate] {
        switch format {
        case .apns: apns
        case .fcm: fcm
        }
    }

    // MARK: - APNs, for simctl

    private static let apns: [PushTemplate] = [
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

    // MARK: - FCM messages, delivered by the Android SDK

    private static let fcm: [PushTemplate] = [
        PushTemplate(
            id: "notification", title: "Notification", symbol: "bell",
            note: "Goes to the app's FirebaseMessagingService if it has one; otherwise Lantern shows it for the app.",
            payload: #"{"notification":{"title":"Your order is ready","body":"Flat White ×2 is waiting at the counter."}}"#
        ),
        PushTemplate(
            id: "data", title: "Data Only", symbol: "shippingbox",
            note: "No notification part: Firebase hands it to onMessageReceived, in the foreground and in the background. Data values must be strings.",
            payload: #"{"data":{"sync":"orders","since":"2026-11-28T08:00:00Z"}}"#
        ),
        PushTemplate(
            id: "deeplink", title: "Deep Link", symbol: "link",
            note: "data entries become extras of the intent that opens the app when the notification is tapped.",
            payload: #"{"notification":{"title":"Order #51K2M","body":"Tap to track your courier."},"#
                + #""data":{"deeplink":"brew://orders/ord_51k2m","orderId":"ord_51k2m"}}"#
        ),
        PushTemplate(
            id: "channel", title: "On a Channel", symbol: "slider.horizontal.below.rectangle",
            note: "Posted on the app's own channel when it created one with this id, else on Lantern's lantern_push channel.",
            payload: #"{"notification":{"title":"Courier is outside","body":"Your order is at the door."},"#
                + #""android":{"priority":"high","notification":{"channel_id":"orders"}}}"#
        ),
        PushTemplate(
            id: "tag", title: "Replacing (Tag)", symbol: "square.stack",
            note: "A notification with the same tag replaces the one before it instead of stacking.",
            payload: #"{"notification":{"title":"Order #51K2M","body":"Brewing — ready in 4 min"},"#
                + #""android":{"notification":{"tag":"order-51k2m"}}}"#
        ),
        PushTemplate(
            id: "image", title: "With Image", symbol: "photo",
            note: "notification.image is downloaded by the device and shown expanded.",
            payload: #"{"notification":{"title":"New seasonal drink","body":"Pumpkin spice is back.","#
                + #""image":"https://picsum.photos/seed/brew/600/400"}}"#
        ),
    ]
}
