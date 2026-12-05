//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import android.util.Log
import dev.lantern.android.Lantern
import dev.lantern.android.runtime.DevicePlugin
import dev.lantern.android.runtime.Hub
import dev.lantern.android.runtime.PeerId
import dev.lantern.protocol.AppCapability
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.PluginId
import dev.lantern.protocol.PushChannel
import dev.lantern.protocol.PushDelivery
import dev.lantern.protocol.PushDeliveryResult
import dev.lantern.protocol.PushDeviceMessage
import dev.lantern.protocol.PushHostMessage
import dev.lantern.protocol.PushStatus
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerializationException

/**
 * What the push inspector needs from the platform: on a device, [AndroidNotifications].
 * Kept apart so that the protocol rules can be tested without Android.
 */
internal interface NotificationSystem {
    /** Called when the plugin activates and deactivates: start and stop watching the app. */
    fun start() = Unit

    fun stop() = Unit

    suspend fun status(): PushStatus

    /** Removes all of the app's notifications; returns once they are gone from [status]. */
    suspend fun clearDelivered()

    /** Delivers [payload] as the app would receive it from FCM (docs/protocol.md §10.5). */
    suspend fun deliver(payload: PushPayload): PushDeliveryResult.Outcome
}

/**
 * Notification state and push delivery (docs/protocol.md §7.6): the Kotlin twin of the Swift
 * SDK's `PushPlugin`, which also delivers, since Android has no `simctl push`.
 *
 * - A host gets the status when it connects; `refresh` sends it to every host.
 * - `clearDelivered` removes the app's notifications, then every host gets the status.
 * - `deliver` is answered with `delivery` to the host that asked, then every host gets the
 *   status. A payload that isn't an FCM message is answered `failed`, saying why.
 *
 * **Concurrency.** Requests queue up in [requests] and one coroutine of the plugin's own
 * handles them in order of arrival, so a delivery that waits (for an image download, say)
 * never holds up the runtime, and answers leave in the order the requests came.
 */
internal class PushPlugin(
    private val system: NotificationSystem,
    dispatcher: CoroutineDispatcher = Dispatchers.Default,
) : DevicePlugin {
    override val id: PluginId = PluginId.Push

    override val capabilities: Set<String> = setOf(AppCapability.PUSH_DELIVERY)

    private val confined = dispatcher.limitedParallelism(1, "Lantern push")
    private val scope = CoroutineScope(
        SupervisorJob() + confined +
            CoroutineExceptionHandler { _, error -> Log.e(Lantern.LOG_TAG, "Lantern's push inspector failed", error) },
    )

    private class Request(val message: PushHostMessage, val from: PeerId)

    /** Bounded: a host sending faster than pushes are delivered waits, rather than queueing without end. */
    private val requests = Channel<Request>(capacity = 16)

    // Confined state.
    private var hub: Hub? = null

    override suspend fun activate(hub: Hub): Unit = withContext(confined) {
        this@PushPlugin.hub = hub
        system.start()
        scope.launch {
            for (request in requests) handle(request.message, request.from, hub)
        }
    }

    override suspend fun deactivate(): Unit = withContext(confined) {
        scope.cancel()
        requests.cancel()
        system.stop()
        hub = null
    }

    override suspend fun peerDidConnect(peer: PeerId): Unit = withContext(confined) {
        hub?.send(PushChannel, PushDeviceMessage.Status(system.status()), to = peer)
    }

    override suspend fun receive(envelope: Envelope, from: PeerId) {
        val message = try {
            PushChannel.decodeHost(envelope)
        } catch (_: SerializationException) {
            return // From a newer host, perhaps; nothing this SDK can answer.
        }
        requests.send(Request(message, from))
    }

    private suspend fun handle(message: PushHostMessage, from: PeerId, hub: Hub) {
        when (message) {
            is PushHostMessage.Refresh -> Unit
            is PushHostMessage.ClearDelivered -> system.clearDelivered()
            is PushHostMessage.Deliver -> {
                val result = PushDeliveryResult(message.delivery.id, deliver(message.delivery))
                hub.send(PushChannel, PushDeviceMessage.Delivery(result), to = from)
            }
        }
        hub.send(PushChannel, PushDeviceMessage.Status(system.status()))
    }

    private suspend fun deliver(delivery: PushDelivery): PushDeliveryResult.Outcome = try {
        system.deliver(PushPayload.parse(delivery.payloadJson))
    } catch (invalid: InvalidPushPayload) {
        PushDeliveryResult.Outcome.Failed(invalid.message.orEmpty())
    }
}
