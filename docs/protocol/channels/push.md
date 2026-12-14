# The push channel

[← The Lantern wire protocol](../README.md)

| Direction | Message | JSON |
|---|---|---|
| host | `refresh` | `{"refresh":{}}` |
| host | `clearDelivered` | `{"clearDelivered":{}}` |
| device | `status(PushStatus)` | `{"status":{"_0":{…}}}` |

- **On connect:** `status`.
- **`refresh`** → `status` to every host. **`clearDelivered`** removes the app's notifications
  from Notification Center, then → `status`.
The app never delivers a push itself. For an iOS Simulator app the host runs
`xcrun simctl push <udid> <bundle id> <payload.apns>`, which takes the real system path, and
only asks for `status` afterwards. A physical iOS device needs APNs, which Lantern doesn't
use.

**`PushStatus`**

| Field | Type | | Meaning |
|---|---|---|---|
| `authorization` | string | required | `notDetermined`, `denied`, `authorized`, `provisional`, `ephemeral`, `unknown` |
| `alertsEnabled`, `badgesEnabled`, `soundsEnabled` | bool | required | |
| `isRegisteredForRemoteNotifications` | bool | required | |
| `delivered` | [`DeliveredNotification`] | required | What is shown now, newest first, at most 50. |

**`DeliveredNotification`** `{id, date, title, subtitle, body, categoryIdentifier,
threadIdentifier, userInfoJSON?, isRemote}`. `userInfoJSON` is the notification's custom data as
JSON text (for a remote notification, the whole payload).
