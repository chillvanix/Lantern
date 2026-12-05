//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import kotlin.time.Instant

/**
 * A [PushPayload] in the form Google Play services hands a message to an app: the extras of
 * the `com.google.android.c2dm.intent.RECEIVE` intent that Firebase Messaging reads.
 *
 * The keys are Firebase's (`Constants.MessagePayloadKeys` and `MessageNotificationKeys`):
 * the `data` entries as they are, the delivery fields under `google.*`, and the notification
 * under `gcm.n.*`, with `gcm.n.e` marking it a notification message. Every value is a string,
 * which is how Firebase reads each of them.
 */
internal object FcmIntentExtras {
    /** Who sent it, as `RemoteMessage.getFrom()` reports it; a backend would put its sender id here. */
    const val SENDER: String = "lantern"

    fun of(payload: PushPayload, messageId: String, sentAt: Instant): Map<String, String> = buildMap {
        putAll(payload.data)
        put("from", SENDER)
        put("google.message_id", messageId)
        put("google.sent_time", sentAt.toEpochMilliseconds().toString())
        val android = payload.android
        android.priority?.let { priority ->
            put("google.original_priority", priority)
            put("google.delivered_priority", priority)
        }
        android.collapseKey?.let { put("collapse_key", it) }
        android.ttl?.let { ttl -> seconds(ttl)?.let { put("google.ttl", it.toString()) } }
        if (payload.isNotification) putAll(notification(payload))
    }

    private fun notification(payload: PushPayload): Map<String, String> {
        val options = payload.android.notification
        return listOfNotNull(
            "gcm.n.e" to "1",
            payload.title?.let { "gcm.n.title" to it },
            payload.body?.let { "gcm.n.body" to it },
            payload.image?.let { "gcm.n.image" to it },
            options?.channelId?.let { "gcm.n.android_channel_id" to it },
            options?.tag?.let { "gcm.n.tag" to it },
            options?.clickAction?.let { "gcm.n.click_action" to it },
            options?.notificationCount?.let { "gcm.n.notification_count" to it.toString() },
            options?.notificationPriority?.let { priority -> notificationPriority(priority)?.let { "gcm.n.notification_priority" to it.toString() } },
        ).toMap()
    }

    /** `"3600s"` or `"1.5s"`, FCM's duration format, as whole seconds; `null` when it isn't one. */
    fun seconds(duration: String): Long? = duration.removeSuffix("s").takeIf { it != duration }?.toDoubleOrNull()?.toLong()

    /** FCM's `NotificationPriority` names as `Notification.priority` values, -2 to 2. */
    fun notificationPriority(name: String): Int? = when (name) {
        "PRIORITY_MIN" -> -2
        "PRIORITY_LOW" -> -1
        "PRIORITY_DEFAULT" -> 0
        "PRIORITY_HIGH" -> 1
        "PRIORITY_MAX" -> 2
        else -> null
    }
}
