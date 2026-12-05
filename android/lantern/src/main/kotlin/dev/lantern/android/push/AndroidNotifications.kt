//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import android.Manifest
import android.app.Application
import android.app.Notification
import android.app.NotificationManager
import android.content.pm.PackageManager
import android.os.Build
import android.service.notification.StatusBarNotification
import dev.lantern.protocol.DeliveredNotification
import dev.lantern.protocol.NotificationPermission
import dev.lantern.protocol.PushDeliveryResult
import dev.lantern.protocol.PushStatus
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds
import kotlin.time.Instant
import kotlinx.coroutines.delay
import kotlinx.coroutines.withTimeoutOrNull

/**
 * The push inspector's platform side on Android (docs/protocol.md §10.5): the app's
 * notification state from [NotificationManager], and delivery through Firebase Messaging
 * when the app has it ([FirebaseMessagingBridge]), else as a notification Lantern posts for
 * the app ([LocalNotifier]).
 *
 * NotificationManager applies posts and cancellations a moment later, on its own thread; the
 * methods that change the shade wait (briefly) until [status] shows the change, so the status
 * sent right after reflects what the host just did.
 */
internal class AndroidNotifications(
    private val application: Application,
    private val firebase: FirebaseMessagingBridge = FirebaseMessagingBridge(application),
    private val notifier: LocalNotifier = LocalNotifier(application),
    private val activity: LatestActivity = LatestActivity(application),
) : NotificationSystem {
    private val manager: NotificationManager = application.getSystemService(NotificationManager::class.java)

    override fun start() = activity.start()

    override fun stop() = activity.stop()

    override suspend fun status(): PushStatus {
        val enabled = manager.areNotificationsEnabled()
        val permission = notificationPermission()
        return PushStatus(
            authorization = when {
                enabled -> PushStatus.Authorization.Authorized
                permission == NotificationPermission.NotGranted -> PushStatus.Authorization.NotDetermined
                else -> PushStatus.Authorization.Denied
            },
            // Android decides alerts, badges and sounds per channel; the app-wide switch is all there is.
            alertsEnabled = enabled,
            badgesEnabled = enabled,
            soundsEnabled = enabled,
            isRegisteredForRemoteNotifications = firebase.isAutoInitEnabled(),
            delivered = activeNotifications()
                .sortedByDescending { it.postTime }
                .take(PushStatus.MAXIMUM_DELIVERED)
                .map(::delivered),
            notificationPermission = permission,
        )
    }

    override suspend fun clearDelivered() {
        manager.cancelAll()
        awaitShade { it.isEmpty() }
    }

    override suspend fun deliver(payload: PushPayload): PushDeliveryResult.Outcome {
        val route = firebase.route()
        if (route != null) {
            firebase.deliver(route, payload)
            return PushDeliveryResult.Outcome.MessagingService(route.serviceClassName)
        }
        if (!payload.isNotification) {
            return PushDeliveryResult.Outcome.Failed(
                "A data-only message needs a FirebaseMessagingService to receive it, and this app has none. " +
                    "Add a notification title or body to show it as a notification instead.",
            )
        }
        if (!manager.areNotificationsEnabled()) {
            return PushDeliveryResult.Outcome.Failed(notificationsOffReason())
        }
        val posted = notifier.post(payload)
        awaitShade { shown -> shown.any { it.tag == posted.tag && it.id == posted.id } }
        return PushDeliveryResult.Outcome.LocalNotification(notificationId(posted.tag, posted.id))
    }

    /** Android 13's runtime permission, as precisely as an app can know it. */
    private fun notificationPermission(): NotificationPermission {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU) return NotificationPermission.NotRequired
        val permission = Manifest.permission.POST_NOTIFICATIONS
        if (application.checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED) return NotificationPermission.Granted
        return if (activity.current?.shouldShowRequestPermissionRationale(permission) == true) {
            NotificationPermission.DeniedCanAskAgain
        } else {
            NotificationPermission.NotGranted
        }
    }

    private fun notificationsOffReason(): String = when (notificationPermission()) {
        NotificationPermission.NotGranted, NotificationPermission.DeniedCanAskAgain ->
            "Notifications are off: the app doesn't have the POST_NOTIFICATIONS permission. Ask for it in the app, then send again."
        else -> "Notifications are off for this app in the system settings."
    }

    private fun activeNotifications(): List<StatusBarNotification> = manager.activeNotifications.toList()

    private suspend fun awaitShade(timeout: Duration = 1.seconds, condition: (List<StatusBarNotification>) -> Boolean) {
        withTimeoutOrNull(timeout) {
            while (!condition(activeNotifications())) delay(25.milliseconds)
        }
    }

    private fun delivered(shown: StatusBarNotification): DeliveredNotification {
        val notification = shown.notification
        val extras = notification.extras
        val data = extras.getString(LocalNotifier.DATA_EXTRA)
        return DeliveredNotification(
            id = notificationId(shown.tag, shown.id),
            date = Instant.fromEpochMilliseconds(shown.postTime),
            title = extras.getCharSequence(Notification.EXTRA_TITLE)?.toString().orEmpty(),
            subtitle = extras.getCharSequence(Notification.EXTRA_SUB_TEXT)?.toString().orEmpty(),
            body = extras.getCharSequence(Notification.EXTRA_TEXT)?.toString().orEmpty(),
            categoryIdentifier = notification.category.orEmpty(),
            threadIdentifier = notification.group.orEmpty(),
            userInfoJson = data,
            isRemote = data != null || shown.tag?.startsWith(FirebaseMessagingBridge.NOTIFICATION_TAG_PREFIX) == true,
            channelId = notification.channelId,
        )
    }

    companion object {
        /** `"<tag>:<id>"`, or `"<id>"` without a tag (docs/protocol.md §10.5). */
        fun notificationId(tag: String?, id: Int): String = if (tag == null) "$id" else "$tag:$id"
    }
}
