//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import dev.lantern.android.runtime.PeerId
import dev.lantern.android.runtime.RecordingHub
import dev.lantern.protocol.AppCapability
import dev.lantern.protocol.MockRule
import dev.lantern.protocol.NetworkChannel
import dev.lantern.protocol.NetworkDeviceMessage
import dev.lantern.protocol.NetworkHostMessage
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.milliseconds
import kotlin.uuid.Uuid
import kotlinx.coroutines.runBlocking
import kotlinx.io.bytestring.ByteString

/** The network channel: history, live updates, clearing, and who owns which mock rules. */
class NetworkPluginTest {
    private val recorder = NetworkRecorder()
    private val mocks = ResponseMocks()
    private val plugin = NetworkPlugin(recorder, mocks, coalescing = 10.milliseconds)
    private val hub = RecordingHub()
    private val first = PeerId(1)
    private val second = PeerId(2)

    @AfterTest
    fun deactivate() = runBlocking<Unit> {
        plugin.deactivate()
    }

    @Test
    fun advertisesResponseMocks() {
        assertEquals(setOf(AppCapability.RESPONSE_MOCKS), plugin.capabilities)
    }

    @Test
    fun aHostGetsTheHistoryWhenItConnects() = runBlocking<Unit> {
        val id = recorder.begin("GET", "https://api.test/menu", emptyList())
        plugin.activate(hub)

        plugin.peerDidConnect(first)

        val sent = nextSent { it.to == first }
        assertEquals(listOf(id), assertIs<NetworkDeviceMessage.History>(sent.message).transactions.map { it.id })
    }

    /** One message could exceed the frame limit; history goes out as `history` and then `update`s. */
    @Test
    fun aLargeHistoryIsSentInChunks() = runBlocking<Unit> {
        val bodySize = 2 * 1024 * 1024
        repeat(4) { index ->
            val id = recorder.begin("GET", "https://api.test/image/$index", emptyList())
            recorder.finish(id, BodyCapture.of(ByteArray(bodySize), limit = bodySize).toHttpBody("image/png"))
        }
        plugin.activate(hub)

        plugin.peerDidConnect(first)

        val chunks = List(2) { nextSent { it.to == first }.message }
        assertEquals(2, assertIs<NetworkDeviceMessage.History>(chunks[0]).transactions.size)
        assertEquals(2, assertIs<NetworkDeviceMessage.Update>(chunks[1]).transactions.size)
    }

    @Test
    fun newRequestsReachEveryHost() = runBlocking<Unit> {
        plugin.activate(hub)

        val id = recorder.begin("POST", "https://api.test/orders", emptyList())

        val sent = hub.next()
        assertEquals(null, sent.to)
        assertEquals(listOf(id), assertIs<NetworkDeviceMessage.Update>(sent.message).transactions.map { it.id })
    }

    @Test
    fun clearEmptiesTheRecordAndTellsEveryHost() = runBlocking<Unit> {
        recorder.begin("GET", "https://api.test/menu", emptyList())
        plugin.activate(hub)

        plugin.receive(NetworkChannel.encodeHost(NetworkHostMessage.Clear), from = first)

        assertEquals(null, nextSent { it.message is NetworkDeviceMessage.Cleared }.to)
        assertTrue(recorder.transactions.history().isEmpty())
    }

    /** A second host connecting with no rules mustn't wipe the first one's; each host's rules leave with it. */
    @Test
    fun rulesBelongToTheHostThatSentThem() = runBlocking<Unit> {
        plugin.activate(hub)
        val rule = MockRule(Uuid.random(), urlPattern = "https://mock.lantern.test/a")

        plugin.receive(NetworkChannel.encodeHost(NetworkHostMessage.SetMocks(listOf(rule))), from = first)
        plugin.receive(NetworkChannel.encodeHost(NetworkHostMessage.SetMocks(emptyList())), from = second)
        assertEquals(listOf(rule.id), mocks.all.map { it.id })

        plugin.peerDidDisconnect(second, isLast = false)
        assertEquals(listOf(rule.id), mocks.all.map { it.id })
        plugin.peerDidDisconnect(first, isLast = true)
        assertTrue(mocks.all.isEmpty())
    }

    @Test
    fun hostsRulesApplyInTheOrderTheHostsSentThem() = runBlocking<Unit> {
        plugin.activate(hub)
        val fromFirst = MockRule(Uuid.random(), urlPattern = "https://mock.lantern.test/*", body = ByteString(byteArrayOf(1)))
        val fromSecond = MockRule(Uuid.random(), urlPattern = "https://mock.lantern.test/*", body = ByteString(byteArrayOf(2)))

        plugin.receive(NetworkChannel.encodeHost(NetworkHostMessage.SetMocks(listOf(fromFirst))), from = first)
        plugin.receive(NetworkChannel.encodeHost(NetworkHostMessage.SetMocks(listOf(fromSecond))), from = second)
        plugin.receive(NetworkChannel.encodeHost(NetworkHostMessage.SetMocks(listOf(fromFirst))), from = first)

        assertEquals(fromFirst.id, mocks.match("GET", "https://mock.lantern.test/x")?.id)
    }

    @Test
    fun stoppingDropsEveryRule() = runBlocking<Unit> {
        plugin.activate(hub)
        plugin.receive(NetworkChannel.encodeHost(NetworkHostMessage.SetMocks(listOf(MockRule(Uuid.random(), urlPattern = "*")))), from = first)

        plugin.deactivate()

        assertTrue(mocks.all.isEmpty())
    }

    /**
     * The next message that [matches]. The live stream also sends what was recorded before
     * the plugin activated, at a time of its own; those broadcasts are skipped.
     */
    private suspend fun nextSent(matches: (RecordingHub.Sent) -> Boolean): RecordingHub.Sent {
        while (true) {
            val sent = hub.next()
            if (matches(sent)) return sent
        }
    }
}
