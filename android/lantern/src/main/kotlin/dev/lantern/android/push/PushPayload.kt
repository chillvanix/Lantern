//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import kotlinx.serialization.SerializationException
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonNull
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.intOrNull

/**
 * A push as a host sends it to `deliver` (docs/protocol.md §7.6): an FCM HTTP v1 `message`
 * without a target. Only the fields an Android app can see are read; any other member (a
 * `token`, `apns`, `webpush`) is ignored, so a backend's real message can be pasted as it is.
 *
 * The rules are FCM's own, so that what works here works from the backend too: `data` values
 * are strings, and a `data` key may not be one FCM reserves.
 */
internal data class PushPayload(
    val notification: Notification?,
    val data: Map<String, String>,
    val android: AndroidConfig,
) {
    /** What the notification shows; the `android.notification` values take precedence, as in FCM. */
    data class Notification(val title: String?, val body: String?, val image: String?)

    /** FCM's `AndroidConfig`, the fields of it that change what the app receives. */
    data class AndroidConfig(
        /** `"high"` or `"normal"`; FCM's default is normal. */
        val priority: String?,
        val collapseKey: String?,
        /** `"3600s"`, as FCM writes durations. */
        val ttl: String?,
        val notification: AndroidNotification?,
    )

    data class AndroidNotification(
        val title: String?,
        val body: String?,
        val image: String?,
        val channelId: String?,
        /** A notification with the same tag replaces this one. */
        val tag: String?,
        /** An intent action that an activity of the app filters for; tapping opens it. */
        val clickAction: String?,
        /** The count a launcher shows on the app's icon. */
        val notificationCount: Int?,
        /** `PRIORITY_MIN` … `PRIORITY_MAX`; on Android 8 and later the channel decides instead. */
        val notificationPriority: String?,
    )

    /** The title shown: `android.notification.title`, else `notification.title`. */
    val title: String? get() = android.notification?.title ?: notification?.title

    val body: String? get() = android.notification?.body ?: notification?.body

    val image: String? get() = android.notification?.image ?: notification?.image

    /** Whether there is anything to show, which makes it a notification message in FCM's terms. */
    val isNotification: Boolean get() = title != null || body != null

    companion object {
        /** @throws InvalidPushPayload saying what is wrong, in words for the host's user. */
        fun parse(json: String): PushPayload {
            val root = try {
                Json.parseToJsonElement(json)
            } catch (error: SerializationException) {
                throw InvalidPushPayload("The payload isn't valid JSON: ${error.message?.lineSequence()?.first()}")
            }
            val message = root as? JsonObject ?: throw InvalidPushPayload("The payload must be a JSON object, an FCM message.")
            val android = message.objectAt("android")
            return PushPayload(
                notification = message.objectAt("notification")?.let { notification ->
                    Notification(notification.stringAt("title"), notification.stringAt("body"), notification.stringAt("image"))
                },
                data = message.objectAt("data")?.let(::dataEntries).orEmpty(),
                android = AndroidConfig(
                    priority = android?.stringAt("priority")?.lowercase(),
                    collapseKey = android?.stringAt("collapse_key"),
                    ttl = android?.stringAt("ttl"),
                    notification = android?.objectAt("notification")?.let(::androidNotification),
                ),
            )
        }

        private fun androidNotification(notification: JsonObject) = AndroidNotification(
            title = notification.stringAt("title"),
            body = notification.stringAt("body"),
            image = notification.stringAt("image"),
            channelId = notification.stringAt("channel_id"),
            tag = notification.stringAt("tag"),
            clickAction = notification.stringAt("click_action"),
            notificationCount = notification.intAt("notification_count"),
            notificationPriority = notification.stringAt("notification_priority"),
        )

        private fun dataEntries(data: JsonObject): Map<String, String> = data.mapValues { (key, value) ->
            if (isReserved(key)) throw InvalidPushPayload("\"$key\" can't be a data key: FCM reserves it.")
            (value as? JsonPrimitive)?.takeIf { it.isString }?.content
                ?: throw InvalidPushPayload("Data values must be strings, as in FCM: \"$key\" is $value.")
        }

        /** FCM refuses these data keys: they would collide with what it adds to the message. */
        fun isReserved(key: String): Boolean = key in RESERVED_KEYS || key.startsWith("google") || key.startsWith("gcm")

        private val RESERVED_KEYS = setOf("from", "notification", "message_type")

        private fun JsonObject.objectAt(key: String): JsonObject? = when (val value = this[key]) {
            null, JsonNull -> null
            is JsonObject -> value
            else -> throw InvalidPushPayload("\"$key\" must be an object.")
        }

        private fun JsonObject.stringAt(key: String): String? = when (val value = this[key]) {
            null, JsonNull -> null
            is JsonPrimitive if value.isString -> value.content
            else -> throw InvalidPushPayload("\"$key\" must be a string.")
        }

        private fun JsonObject.intAt(key: String): Int? = when (val value: JsonElement? = this[key]) {
            null, JsonNull -> null
            is JsonPrimitive if !value.isString && value.intOrNull != null -> value.intOrNull
            else -> throw InvalidPushPayload("\"$key\" must be a whole number.")
        }
    }
}

/** A payload no FCM backend could send; [message] says why. */
internal class InvalidPushPayload(message: String) : Exception(message)
