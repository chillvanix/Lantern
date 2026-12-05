//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.push

import dev.lantern.android.runtime.PeerId
import dev.lantern.android.runtime.RecordingHub
import dev.lantern.protocol.AppCapability
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.PluginId
import dev.lantern.protocol.PushChannel
import dev.lantern.protocol.PushDelivery
import dev.lantern.protocol.PushDeliveryResult
import dev.lantern.protocol.PushDeviceMessage
import dev.lantern.protocol.PushHostMessage
import dev.lantern.protocol.PushStatus
import java.util.Collections
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.milliseconds
import kotlin.uuid.Uuid
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.runBlocking
import kotlinx.io.bytestring.ByteString

/** The push channel's rules, with the platform replaced by [FakeNotifications]. */
class PushPluginTest {
    private val system = FakeNotifications()
    private val plugin = PushPlugin(system)
    private val hub = RecordingHub()
    private val first = PeerId(1)

    @BeforeTest
    fun activate() = runBlocking<Unit> {
        plugin.activate(hub)
    }

    @AfterTest
    fun deactivate() = runBlocking<Unit> {
        plugin.deactivate()
    }

    @Test
    fun advertisesDelivery() {
        assertEquals(setOf(AppCapability.PUSH_DELIVERY), plugin.capabilities)
    }

    @Test
    fun watchesTheAppOnlyWhileActive() = runBlocking<Unit> {
        assertEquals(listOf("start"), system.events.toList())

        plugin.deactivate()

        assertEquals(listOf("start", "stop"), system.events.toList())
    }

    @Test
    fun aHostGetsTheStatusWhenItConnects() = runBlocking<Unit> {
        plugin.peerDidConnect(first)

        val sent = hub.next()
        assertEquals(first, sent.to)
        assertEquals(PushDeviceMessage.Status(system.currentStatus), sent.message)
    }

    @Test
    fun refreshSendsTheStatusToEveryHost() = runBlocking<Unit> {
        plugin.receive(PushChannel.encodeHost(PushHostMessage.Refresh), first)

        val sent = hub.next()
        assertNull(sent.to)
        assertIs<PushDeviceMessage.Status>(sent.message)
    }

    @Test
    fun clearDeliveredClearsThenSendsTheStatus() = runBlocking<Unit> {
        plugin.receive(PushChannel.encodeHost(PushHostMessage.ClearDelivered), first)

        assertIs<PushDeviceMessage.Status>(hub.next().message)
        assertEquals(listOf("start", "clear", "status"), system.events.toList())
    }

    @Test
    fun aDeliveryIsAnsweredToItsHostThenTheStatusToAll() = runBlocking<Unit> {
        val id = Uuid.random()
        plugin.receive(deliver(id, """{"notification":{"title":"Ready"}}"""), first)

        val answer = hub.next()
        assertEquals(first, answer.to)
        val result = assertIs<PushDeviceMessage.Delivery>(answer.message).result
        assertEquals(PushDeliveryResult(id, PushDeliveryResult.Outcome.LocalNotification("lantern:1")), result)
        assertEquals("Ready", system.delivered.single().title)

        val status = hub.next()
        assertNull(status.to)
        assertIs<PushDeviceMessage.Status>(status.message)
    }

    @Test
    fun aPayloadThatIsNoFcmMessageFailsAndSaysWhy() = runBlocking<Unit> {
        plugin.receive(deliver(Uuid.random(), """{"aps":{"alert":"Hi"},"data":{"badge":3}}"""), first)

        val outcome = assertIs<PushDeviceMessage.Delivery>(hub.next().message).result.outcome
        assertEquals(PushDeliveryResult.Outcome.Failed("Data values must be strings, as in FCM: \"badge\" is 3."), outcome)
        assertTrue(system.delivered.isEmpty())
    }

    /** Requests are handled in order, even when one waits (an image download, say). */
    @Test
    fun answersLeaveInTheOrderRequestsCame() = runBlocking<Unit> {
        val slow = Uuid.random()
        val fast = Uuid.random()
        val release = system.holdNextDelivery()

        plugin.receive(deliver(slow, """{"notification":{"title":"slow"}}"""), first)
        plugin.receive(deliver(fast, """{"notification":{"title":"fast"}}"""), first)
        release.complete(Unit)

        val answers = List(4) { hub.next().message }.filterIsInstance<PushDeviceMessage.Delivery>().map { it.result.id }
        assertEquals(listOf(slow, fast), answers)
    }

    @Test
    fun ignoresMessagesItCannotRead() = runBlocking<Unit> {
        plugin.receive(Envelope(PluginId.Push, ByteString("""{"future":{}}""".encodeToByteArray())), first)
        plugin.receive(PushChannel.encodeHost(PushHostMessage.Refresh), first)

        assertIs<PushDeviceMessage.Status>(hub.next().message) // only the refresh's answer
        assertNull(hub.nextOrNull(200.milliseconds))
    }

    private fun deliver(id: Uuid, payload: String) = PushChannel.encodeHost(PushHostMessage.Deliver(PushDelivery(id, payload)))

    /** Delivers into a list and records what it was asked to do. */
    private class FakeNotifications : NotificationSystem {
        val events: MutableList<String> = Collections.synchronizedList(mutableListOf())
        val delivered: MutableList<PushPayload> = Collections.synchronizedList(mutableListOf())
        val currentStatus = PushStatus(
            authorization = PushStatus.Authorization.Authorized, alertsEnabled = true, badgesEnabled = true, soundsEnabled = true,
            isRegisteredForRemoteNotifications = false, delivered = emptyList(),
        )
        @Volatile
        private var gate: CompletableDeferred<Unit>? = null

        /** The next delivery waits until the returned gate completes. */
        fun holdNextDelivery(): CompletableDeferred<Unit> = CompletableDeferred<Unit>().also { gate = it }

        override fun start() {
            events += "start"
        }

        override fun stop() {
            events += "stop"
        }

        override suspend fun status(): PushStatus = currentStatus.also { events += "status" }

        override suspend fun clearDelivered() {
            events += "clear"
        }

        override suspend fun deliver(payload: PushPayload): PushDeliveryResult.Outcome {
            gate?.let { waiting ->
                gate = null
                waiting.await()
            }
            delivered += payload
            return PushDeliveryResult.Outcome.LocalNotification("lantern:${delivered.size}")
        }
    }
}
