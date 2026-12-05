//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.drawable.AdaptiveIconDrawable
import android.os.Build
import android.os.Bundle
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.io.InputStream
import java.net.URL
import java.util.concurrent.atomic.AtomicInteger
import kotlin.time.Duration.Companion.seconds
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive

/**
 * Shows a push as a notification on the app's behalf, for an app without Firebase Messaging —
 * built the way Firebase builds the notification of a message that reaches an app in the
 * background, so it looks and behaves like the real thing:
 *
 * - title, body and image from the payload (`android.notification` first);
 * - on the payload's `channel_id` if the app created that channel, else on [CHANNEL_ID];
 * - tapping opens the activity for `click_action`, else the app's launch activity, with the
 *   `data` entries as intent extras — where an app reads them, as it would from FCM;
 * - a `tag` replaces an earlier notification with the same tag.
 *
 * The `data` entries are also kept in the notification's extras ([DATA_EXTRA]), so that the
 * status can show them as the notification's `userInfoJSON`.
 */
internal class LocalNotifier(private val context: Context) {
    private val manager: NotificationManager = context.getSystemService(NotificationManager::class.java)
    private val nextId = AtomicInteger()

    /** The id to post with: notifications are told apart by tag and id together. */
    class Posted(val tag: String, val id: Int)

    /** Posts [payload], which [PushPayload.isNotification] says has something to show. */
    suspend fun post(payload: PushPayload): Posted {
        val options = payload.android.notification
        // Unique per post, also as the PendingIntent's request code: one reused would carry
        // the extras of the push it was first made for.
        val serial = nextId.incrementAndGet()
        // A tag of the payload's own replaces: Firebase posts tagged notifications with id 0.
        val posted = if (options?.tag != null) Posted(options.tag, 0) else Posted(DEFAULT_TAG, serial)
        val image = payload.image?.let { url -> downloadImage(url) }
        val builder = Notification.Builder(context, channelFor(options?.channelId))
            .setSmallIcon(smallIcon())
            .setContentTitle(payload.title)
            .setContentText(payload.body)
            .setAutoCancel(true)
            .setContentIntent(contentIntent(payload, requestCode = serial))
            .addExtras(Bundle().apply { putString(DATA_EXTRA, dataJson(payload.data)) })
        options?.notificationCount?.let(builder::setNumber)
        if (image != null) {
            builder.setLargeIcon(image).setStyle(Notification.BigPictureStyle().bigPicture(image).bigLargeIcon(null as Bitmap?))
        }
        manager.notify(posted.tag, posted.id, builder.build())
        return posted
    }

    /** The payload's channel if the app created it, as Firebase does; else Lantern's own. */
    private fun channelFor(requested: String?): String {
        if (requested != null && manager.getNotificationChannel(requested) != null) return requested
        if (manager.getNotificationChannel(CHANNEL_ID) == null) {
            manager.createNotificationChannel(NotificationChannel(CHANNEL_ID, CHANNEL_NAME, NotificationManager.IMPORTANCE_DEFAULT))
        }
        return CHANNEL_ID
    }

    /**
     * The app's icon, as Firebase uses by default. Android 8.0 can't draw an adaptive icon in
     * the status bar (System UI crashes), so there it falls back to a system icon.
     */
    private fun smallIcon(): Int {
        val icon = context.applicationInfo.icon
        val isAdaptive = Build.VERSION.SDK_INT == Build.VERSION_CODES.O &&
            icon != 0 && context.getDrawable(icon) is AdaptiveIconDrawable
        return if (icon == 0 || isAdaptive) android.R.drawable.ic_dialog_info else icon
    }

    private fun contentIntent(payload: PushPayload, requestCode: Int): PendingIntent? {
        val packageManager = context.packageManager
        val clickAction = payload.android.notification?.clickAction
        val intent = clickAction?.let { Intent(it).setPackage(context.packageName) }
            ?.takeIf { it.resolveActivity(packageManager) != null }
            ?: packageManager.getLaunchIntentForPackage(context.packageName)
            ?: return null
        intent.addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
        for ((key, value) in payload.data) intent.putExtra(key, value)
        return PendingIntent.getActivity(context, requestCode, intent, PendingIntent.FLAG_ONE_SHOT or PendingIntent.FLAG_IMMUTABLE)
    }

    /** Firebase's limits for a notification image: 1 MiB, 5 seconds; without it the notification still shows. */
    private suspend fun downloadImage(url: String): Bitmap? = withContext(Dispatchers.IO) {
        try {
            val connection = URL(url).openConnection().apply {
                connectTimeout = IMAGE_TIMEOUT
                readTimeout = IMAGE_TIMEOUT
            }
            val bytes = connection.getInputStream().use { input -> input.readAtMost(MAXIMUM_IMAGE_SIZE) }
            bytes?.let { BitmapFactory.decodeByteArray(it, 0, it.size) }
        } catch (_: IOException) {
            null
        } catch (_: IllegalArgumentException) {
            null // not a URL Java can open
        }
    }

    /** The whole stream, or `null` as soon as it proves longer than [limit]. */
    private fun InputStream.readAtMost(limit: Int): ByteArray? {
        val output = ByteArrayOutputStream()
        val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
        while (true) {
            val count = read(buffer)
            if (count < 0) return output.toByteArray()
            if (output.size() + count > limit) return null
            output.write(buffer, 0, count)
        }
    }

    companion object {
        /** The channel for pushes whose channel the app didn't create (docs/protocol.md §10.5). */
        const val CHANNEL_ID: String = "lantern_push"
        const val CHANNEL_NAME: String = "Pushes sent from Lantern"
        const val DEFAULT_TAG: String = "lantern"

        /** Where the payload's `data` is kept in the notification, as a JSON object. */
        const val DATA_EXTRA: String = "dev.lantern.push.data"

        private const val MAXIMUM_IMAGE_SIZE = 1024 * 1024
        private val IMAGE_TIMEOUT = 5.seconds.inWholeMilliseconds.toInt()

        fun dataJson(data: Map<String, String>): String = JsonObject(data.toSortedMap().mapValues { JsonPrimitive(it.value) }).toString()
    }
}
