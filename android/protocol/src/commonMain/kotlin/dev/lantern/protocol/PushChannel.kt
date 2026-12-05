//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import dev.lantern.protocol.coding.MessageSerializer
import dev.lantern.protocol.coding.WireDateSerializer
import dev.lantern.protocol.coding.WireUuidSerializer
import dev.lantern.protocol.coding.messageCase
import kotlin.time.Instant
import kotlin.uuid.Uuid
import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable

/**
 * Notification state inside the app, and delivery where the host can't deliver itself
 * (docs/protocol.md §7.6). An iOS Simulator gets its pushes from `simctl push`; an Android
 * app listing [AppCapability.PUSH_DELIVERY] delivers the payload it is given.
 */
public object PushChannel : WireChannel<PushHostMessage, PushDeviceMessage>(
    PluginId.Push,
    PushHostMessage.serializer(),
    PushDeviceMessage.serializer(),
)

@Serializable(with = PushHostMessageSerializer::class)
public sealed interface PushHostMessage {
    @Serializable
    public data object Refresh : PushHostMessage

    /** Removes all of the app's notifications from Notification Center or the shade. */
    @Serializable
    public data object ClearDelivered : PushHostMessage

    /** Answered with `delivery` to this host, then `status` to every host. */
    @Serializable
    public data class Deliver(@SerialName("_0") public val delivery: PushDelivery) : PushHostMessage
}

@Serializable(with = PushDeviceMessageSerializer::class)
public sealed interface PushDeviceMessage {
    @Serializable
    public data class Status(@SerialName("_0") public val status: PushStatus) : PushDeviceMessage

    @Serializable
    public data class Delivery(@SerialName("_0") public val result: PushDeliveryResult) : PushDeviceMessage
}

internal object PushHostMessageSerializer : MessageSerializer<PushHostMessage>(
    "PushHostMessage",
    listOf(
        messageCase("refresh", PushHostMessage.Refresh.serializer()),
        messageCase("clearDelivered", PushHostMessage.ClearDelivered.serializer()),
        messageCase("deliver", PushHostMessage.Deliver.serializer()),
    ),
)

internal object PushDeviceMessageSerializer : MessageSerializer<PushDeviceMessage>(
    "PushDeviceMessage",
    listOf(
        messageCase("status", PushDeviceMessage.Status.serializer()),
        messageCase("delivery", PushDeviceMessage.Delivery.serializer()),
    ),
)

/** A push for the app to deliver to itself. */
@Serializable
public data class PushDelivery(
    /** Chosen by the host; the result carries it back. */
    @Serializable(with = WireUuidSerializer::class) public val id: Uuid,
    /**
     * A JSON object shaped like an FCM HTTP v1 `message` without a target: `notification`,
     * `data` (string values only) and `android`. Text, so the host's editor content arrives
     * exactly as typed.
     */
    @SerialName("payloadJSON") public val payloadJson: String,
)

@Serializable
public data class PushDeliveryResult(
    /** The [PushDelivery.id] this answers. */
    @Serializable(with = WireUuidSerializer::class) public val id: Uuid,
    public val outcome: Outcome,
) {
    @Serializable(with = PushOutcomeSerializer::class)
    public sealed interface Outcome {
        /** Handed to the app's `FirebaseMessagingService`, as Google Play services would. */
        @Serializable
        public data class MessagingService(public val className: String) : Outcome

        /** The app has no messaging service: shown as a notification on its behalf. */
        @Serializable
        public data class LocalNotification(@SerialName("notificationID") public val notificationId: String) : Outcome

        @Serializable
        public data class Failed(public val reason: String) : Outcome
    }
}

internal object PushOutcomeSerializer : MessageSerializer<PushDeliveryResult.Outcome>(
    "PushDeliveryResult.Outcome",
    listOf(
        messageCase("messagingService", PushDeliveryResult.Outcome.MessagingService.serializer()),
        messageCase("localNotification", PushDeliveryResult.Outcome.LocalNotification.serializer()),
        messageCase("failed", PushDeliveryResult.Outcome.Failed.serializer()),
    ),
)

@Serializable
public data class PushStatus(
    public val authorization: Authorization,
    public val alertsEnabled: Boolean,
    public val badgesEnabled: Boolean,
    public val soundsEnabled: Boolean,
    public val isRegisteredForRemoteNotifications: Boolean,
    /** What is shown now, newest first, at most [MAXIMUM_DELIVERED]. */
    public val delivered: List<DeliveredNotification>,
    /** Android's `POST_NOTIFICATIONS` permission; `null` on Apple platforms. */
    public val notificationPermission: NotificationPermission? = null,
) {
    @Serializable
    public enum class Authorization {
        @SerialName("notDetermined") NotDetermined,
        @SerialName("denied") Denied,
        @SerialName("authorized") Authorized,
        @SerialName("provisional") Provisional,
        @SerialName("ephemeral") Ephemeral,
        @SerialName("unknown") Unknown,
    }

    public companion object {
        public const val MAXIMUM_DELIVERED: Int = 50
    }
}

/**
 * Android's `POST_NOTIFICATIONS` permission, as far as an app can know it: Android doesn't
 * say whether a permission it doesn't hold was never asked for or refused for good, so
 * [NotGranted] keeps that ambiguity rather than guessing.
 */
@Serializable
public enum class NotificationPermission {
    /** Before Android 13 there is no runtime permission. */
    @SerialName("notRequired") NotRequired,
    @SerialName("granted") Granted,

    /** Refused once; the app may ask again. */
    @SerialName("deniedCanAskAgain") DeniedCanAskAgain,

    /** Not granted and no rationale to show: never asked, or refused for good. */
    @SerialName("notGranted") NotGranted,
}

@Serializable
public data class DeliveredNotification(
    /** Android: `"<tag>:<id>"`, or `"<id>"` without a tag. */
    public val id: String,
    @Serializable(with = WireDateSerializer::class) public val date: Instant,
    public val title: String,
    public val subtitle: String,
    public val body: String,
    public val categoryIdentifier: String,
    public val threadIdentifier: String,
    /** The notification's custom data as JSON text. */
    @SerialName("userInfoJSON") public val userInfoJson: String? = null,
    public val isRemote: Boolean,
    /** The Android notification channel; `null` on Apple platforms. */
    @SerialName("channelID") public val channelId: String? = null,
)
