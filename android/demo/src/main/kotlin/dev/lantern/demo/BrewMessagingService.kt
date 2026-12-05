//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.demo

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import com.google.firebase.messaging.FirebaseMessagingService
import com.google.firebase.messaging.RemoteMessage
import dev.lantern.android.Lantern
import timber.log.Timber

/**
 * Brew's push handling, as an app with Firebase Messaging has it: a data message starts work
 * (here, a log line), and a notification message that arrives while the app is open is shown
 * by the app itself — Firebase shows it only while the app is in the background.
 */
class BrewMessagingService : FirebaseMessagingService() {
    override fun onMessageReceived(message: RemoteMessage) {
        Lantern.log("Received push ${message.messageId} with data ${message.data}", category = TAG)
        val notification = message.notification
        if (notification == null) {
            Timber.tag(TAG).i("Data message: syncing ${message.data["sync"] ?: "nothing"}")
            return
        }
        Timber.tag(TAG).i("Showing \"${notification.title}\" while Brew is open")
        show(notification, message.data)
    }

    override fun onNewToken(token: String) {
        Timber.tag(TAG).i("New FCM token")
    }

    private fun show(content: RemoteMessage.Notification, data: Map<String, String>) {
        val manager = getSystemService(NotificationManager::class.java)
        if (!manager.areNotificationsEnabled()) return
        manager.createNotificationChannel(NotificationChannel(ORDERS_CHANNEL, "Orders", NotificationManager.IMPORTANCE_DEFAULT))
        val channel = content.channelId?.takeIf { manager.getNotificationChannel(it) != null } ?: ORDERS_CHANNEL
        val open = Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP)
        for ((key, value) in data) open.putExtra(key, value)
        val notification = Notification.Builder(this, channel)
            .setSmallIcon(R.drawable.ic_launcher_foreground)
            .setContentTitle(content.title)
            .setContentText(content.body)
            .setAutoCancel(true)
            .setContentIntent(PendingIntent.getActivity(this, data.hashCode(), open, PendingIntent.FLAG_IMMUTABLE))
            .build()
        manager.notify(content.tag ?: "push", 1, notification)
    }

    private companion object {
        const val TAG = "Push"
        const val ORDERS_CHANNEL = "orders"
    }
}
