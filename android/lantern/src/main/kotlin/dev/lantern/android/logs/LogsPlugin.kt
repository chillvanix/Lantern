//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import android.util.Log
import dev.lantern.android.runtime.DevicePlugin
import dev.lantern.android.runtime.Hub
import dev.lantern.android.runtime.PeerId
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.LogEntry
import dev.lantern.protocol.LogsChannel
import dev.lantern.protocol.LogsDeviceMessage
import dev.lantern.protocol.LogsHostMessage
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
 * The app's log lines (docs/protocol.md §7.4): the Kotlin twin of the Swift SDK's
 * `LogsPlugin`, with the same buffer and the same history and append rules.
 *
 * - A host gets the buffered lines when it connects, as `history` and then `append` chunks
 *   of at most 2 MiB; from then on, every host gets new lines in batches.
 * - `clear` empties the buffer, and every host hears `cleared`.
 *
 * Lines come from [capture], which `Lantern.log` and the Timber tree write to directly, and
 * from [logcat], which this plugin runs for as long as it is active.
 *
 * @param logcat the app's Logcat; `null` reads none (tests of the protocol alone).
 */
internal class LogsPlugin(
    private val capture: LogCapture,
    private val logcat: LogcatTail?,
    private val coalescing: Duration = 150.milliseconds,
    dispatcher: CoroutineDispatcher = Dispatchers.Default,
) : DevicePlugin {
    override val id: PluginId = PluginId.Logs

    private val confined = dispatcher.limitedParallelism(1, "Lantern logs")
    private val scope = CoroutineScope(
        SupervisorJob() + confined +
            CoroutineExceptionHandler { _, error -> Log.e(LogCapture.SDK_TAG, "Lantern's log capture failed", error) },
    )

    // Confined state.
    private var hub: Hub? = null

    override suspend fun activate(hub: Hub): Unit = withContext(confined) {
        this@LogsPlugin.hub = hub
        scope.launch {
            capture.entries.forEachBatch(coalescing) { batch -> hub.send(LogsChannel, LogsDeviceMessage.Append(batch)) }
        }
        if (logcat != null) scope.launch { logcat.run(capture::captureLogcat) }
    }

    override suspend fun deactivate(): Unit = withContext(confined) {
        scope.cancel()
        hub = null
    }

    override suspend fun peerDidConnect(peer: PeerId): Unit = withContext(confined) {
        val hub = hub ?: return@withContext
        val chunks = capture.entries.history().chunkedByBudget(CHUNK_BUDGET, ::estimatedSize)
        hub.send(LogsChannel, LogsDeviceMessage.History(chunks.firstOrNull().orEmpty()), to = peer)
        for (chunk in chunks.drop(1)) hub.send(LogsChannel, LogsDeviceMessage.Append(chunk), to = peer)
    }

    override suspend fun receive(envelope: Envelope, from: PeerId) {
        val message = try {
            LogsChannel.decodeHost(envelope)
        } catch (_: SerializationException) {
            return // From a newer host, perhaps; nothing this SDK can answer.
        }
        withContext(confined) {
            when (message) {
                is LogsHostMessage.Clear -> {
                    capture.entries.removeAll()
                    hub?.send(LogsChannel, LogsDeviceMessage.Cleared)
                }
            }
        }
    }

    companion object {
        /** Keeps every message far below the 64 MiB frame limit (docs/protocol.md §9). */
        const val CHUNK_BUDGET: Long = 2L * 1024 * 1024

        /** The message's UTF-8 size and a flat allowance for the other fields, as on iOS. */
        fun estimatedSize(entry: LogEntry): Long = entry.message.encodeToByteArray().size + 256L
    }
}
