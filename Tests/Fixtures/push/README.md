# Push templates for Android apps

`android-templates.json` is what a host's push editor offers for an app on Android, in place
of the APNs templates it offers for iOS (`PushTemplate.all` in `Apps/Mac/Model/PushStore.swift`).
There is one entry for each iOS template, with the same `id`:

| Field | Meaning |
|---|---|
| `id` | The iOS template it stands for. |
| `title` | The menu item; it differs where Android has no such thing (no badge-only push, no grouping). |
| `note` | What the template shows, and how Android differs from iOS. |
| `payload` | An FCM HTTP v1 `message` without a target: what a host sends as `PushDelivery.payloadJSON` (docs/protocol.md §7.6, §10.5). |

How the iOS templates map:

| iOS | Android | Why |
|---|---|---|
| Alert | `notification.title`/`body` | The same thing. |
| Badge Only | Badge Count: a notification with `notification_count` | Launchers show a notification's count; there is no badge without a notification. |
| Deep Link | `data` next to the notification | Data reaches `onMessageReceived`, or the opened activity as intent extras. |
| Silent (Background) | Data Only, `android.priority: high` | A data message wakes the app's `FirebaseMessagingService`; an app without Firebase can't receive one. |
| With Actions | Click Action: `click_action` | FCM can't define buttons; it names the activity a tap opens. |
| Rich (Service Extension) | Image: `notification.image` | Firebase shows it as a big picture. |
| Time Sensitive | High Priority, on the app's channel | The channel's importance decides how loud a notification is. |
| Grouped Thread | Replace by Tag: `tag` | FCM has no grouping; a tag replaces the earlier notification. |

The Android SDK's `PushTemplatesTest` checks that the file covers every iOS id and that the SDK
delivers every payload.
