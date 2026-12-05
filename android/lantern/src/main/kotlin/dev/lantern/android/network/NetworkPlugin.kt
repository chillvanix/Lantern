//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import android.util.Log
import dev.lantern.android.Lantern
import dev.lantern.android.runtime.DevicePlugin
import dev.lantern.android.runtime.Hub
import dev.lantern.android.runtime.PeerId
import dev.lantern.protocol.AppCapability
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.HttpTransaction
import dev.lantern.protocol.MockRule
import dev.lantern.protocol.NetworkChannel
import dev.lantern.protocol.NetworkDeviceMessage
import dev.lantern.protocol.NetworkHostMessage
import dev.lantern.protocol.PluginId
import dev.lantern.protocol.chunkedByBudget
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerializationException

/**
 * The app's HTTP traffic and the hosts' response mocks (docs/protocol.md §7.3): the Kotlin
 * twin of the Swift SDK's `NetworkPlugin`, with the same rules.
 *
 * - A host gets everything recorded so far when it connects, in chunks well below the frame
 *   limit; from then on, batches of new and changed transactions.
 * - Each host's mock rules are its own. The app uses the rules of every connected host, in
 *   the order the hosts connected, so one host connecting with no rules doesn't wipe
 *   another's; a host's rules leave with it, and the app talks to the real network again
 *   rather than to rules no one can see.
 *
 * Recording itself happens in the HTTP hooks, through [recorder]; this class only speaks
 * the protocol.
 *
 * **Concurrency.** Mock ownership is confined to [confined], the plugin's actor; the stream
 * of updates is a coroutine of its own that touches no plugin state.
 */
internal class NetworkPlugin(
    private val recorder: NetworkRecorder,
    private val mocks: ResponseMocks,
    private val coalescing: Duration = 150.milliseconds,
    dispatcher: CoroutineDispatcher = Dispatchers.Default,
) : DevicePlugin {
    override val id: PluginId = PluginId.Network

    override val capabilities: Set<String> = setOf(AppCapability.RESPONSE_MOCKS)

    private val confined = dispatcher.limitedParallelism(1, "Lantern network")
    private val scope = CoroutineScope(
        SupervisorJob() + confined +
            CoroutineExceptionHandler { _, error -> Log.e(Lantern.LOG_TAG, "Lantern's network stream failed", error) },
    )

    // Confined state.
    private var hub: Hub? = null

    /** Each host's rules; a [LinkedHashMap] keeps the order the hosts first sent theirs. */
    private val mocksByPeer = LinkedHashMap<PeerId, List<MockRule>>()

    override suspend fun activate(hub: Hub): Unit = withContext(confined) {
        this@NetworkPlugin.hub = hub
        scope.launch {
            recorder.transactions.forEachBatch(coalescing) { batch ->
                for (chunk in batch.chunked()) hub.send(NetworkChannel, NetworkDeviceMessage.Update(chunk))
            }
        }
    }

    override suspend fun deactivate(): Unit = withContext(confined) {
        scope.cancel()
        hub = null
        mocksByPeer.clear()
        mocks.removeAll()
    }

    /**
     * History goes out as `history(first chunk)` and `update(next chunk)`…: one message could
     * exceed the frame limit (bodies are base64 in JSON), and the host would drop the link.
     */
    override suspend fun peerDidConnect(peer: PeerId): Unit = withContext(confined) {
        val hub = hub ?: return@withContext
        val chunks = recorder.transactions.history().chunked()
        hub.send(NetworkChannel, NetworkDeviceMessage.History(chunks.firstOrNull().orEmpty()), to = peer)
        for (chunk in chunks.drop(1)) hub.send(NetworkChannel, NetworkDeviceMessage.Update(chunk), to = peer)
    }

    override suspend fun receive(envelope: Envelope, from: PeerId) {
        val message = try {
            NetworkChannel.decodeHost(envelope)
        } catch (_: SerializationException) {
            return // From a newer host, perhaps; nothing this SDK can answer.
        }
        withContext(confined) {
            when (message) {
                is NetworkHostMessage.Clear -> {
                    recorder.transactions.removeAll()
                    hub?.send(NetworkChannel, NetworkDeviceMessage.Cleared)
                }
                is NetworkHostMessage.SetMocks -> {
                    mocksByPeer[from] = message.rules
                    applyMocks()
                }
            }
        }
    }

    override suspend fun peerDidDisconnect(peer: PeerId, isLast: Boolean): Unit = withContext(confined) {
        if (mocksByPeer.remove(peer) != null) applyMocks()
    }

    private fun applyMocks() {
        mocks.replace(mocksByPeer.values.flatten())
    }

    private fun List<HttpTransaction>.chunked(): List<List<HttpTransaction>> = chunkedByBudget(CHUNK_BUDGET, ::estimatedSize)

    companion object {
        /** Keeps every message far below the 64 MiB frame limit (docs/protocol.md §9). */
        const val CHUNK_BUDGET: Long = 8L * 1024 * 1024

        /** Bodies grow by a third as base64; headers and fields get a flat allowance. */
        fun estimatedSize(transaction: HttpTransaction): Long {
            val bodies = (transaction.requestBody?.data?.size ?: 0) + (transaction.responseBody?.data?.size ?: 0)
            return bodies.toLong() * 4 / 3 + 2_048
        }
    }
}
