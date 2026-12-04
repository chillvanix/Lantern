//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import android.util.Log
import dev.lantern.android.Lantern
import dev.lantern.android.runtime.DevicePlugin
import dev.lantern.android.runtime.Hub
import dev.lantern.android.runtime.PeerId
import dev.lantern.android.support.NaturalOrder
import dev.lantern.protocol.DefaultsChannel
import dev.lantern.protocol.DefaultsDeviceMessage
import dev.lantern.protocol.DefaultsEntry
import dev.lantern.protocol.DefaultsHostMessage
import dev.lantern.protocol.DefaultsSnapshot
import dev.lantern.protocol.Envelope
import dev.lantern.protocol.PluginId
import java.io.IOException
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.serialization.SerializationException

/**
 * A live view of the app's preferences: snapshots on request, a fresh snapshot after every
 * change, edits from the host (docs/protocol.md §7.2). The Kotlin twin of the Swift SDK's
 * `DefaultsPlugin`, with the same rules:
 *
 * - a host gets the standard suite when it connects;
 * - `fetch` answers that host, and from then on the suite is *watched*: each change to it
 *   sends a snapshot to every host, at most one per suite every [coalescing];
 * - `set` and `remove` are confirmed by the snapshot that follows, or refused with `failure`.
 *
 * What a suite is lives in the [catalog]; this class only speaks the protocol.
 *
 * **Concurrency.** All state is confined to one coroutine at a time on [confined] — the
 * plugin's actor. It runs on the I/O pool because reading a store reads a file.
 */
internal class DefaultsPlugin(
    private val catalog: PreferenceCatalog,
    private val coalescing: Duration = 200.milliseconds,
    dispatcher: CoroutineDispatcher = Dispatchers.IO,
) : DevicePlugin {
    override val id: PluginId = PluginId.Defaults

    private val confined = dispatcher.limitedParallelism(1, "Lantern defaults")
    private val scope = CoroutineScope(
        SupervisorJob() + confined +
            CoroutineExceptionHandler { _, error -> Log.e(Lantern.LOG_TAG, "Lantern's defaults observer failed", error) },
    )

    // Confined state.
    private var hub: Hub? = null

    /** Suites a host fetched, each observed until the plugin deactivates; `null` is the standard suite. */
    private val watched = mutableSetOf<String?>()

    /** Suites with a snapshot already on its way: later changes ride along with it. */
    private val refreshing = mutableSetOf<String?>()

    override suspend fun activate(hub: Hub): Unit = withContext(confined) {
        this@DefaultsPlugin.hub = hub
        // Like the Swift SDK, the standard suite is watched from the start: it's what every host shows first.
        watch(suite = null)
    }

    override suspend fun deactivate(): Unit = withContext(confined) {
        scope.cancel()
        watched.clear()
        refreshing.clear()
        hub = null
    }

    override suspend fun peerDidConnect(peer: PeerId): Unit = withContext(confined) {
        send(snapshot(suite = null), to = peer)
    }

    override suspend fun receive(envelope: Envelope, from: PeerId) {
        val message = try {
            DefaultsChannel.decodeHost(envelope)
        } catch (_: SerializationException) {
            return // From a newer host, perhaps; nothing this SDK can answer.
        }
        withContext(confined) { handle(message, from) }
    }

    private suspend fun handle(message: DefaultsHostMessage, from: PeerId) {
        when (message) {
            is DefaultsHostMessage.Fetch -> {
                watch(message.suite)
                send(snapshot(message.suite), to = from)
            }
            is DefaultsHostMessage.Set -> change(message.key, message.suite, from) { set(message.key, message.value) }
            is DefaultsHostMessage.Remove -> change(message.key, message.suite, from) { remove(message.key) }
        }
    }

    /** Makes one change; the snapshot that follows confirms it, a `failure` to [peer] refuses it. */
    private suspend fun change(key: String, suite: String?, peer: PeerId, write: suspend PreferenceStore.() -> Unit) {
        val store = catalog.store(suite)
        if (store == null) {
            send(DefaultsDeviceMessage.Failure(key, suite, "\"$suite\" can't be the name of a preferences file."), to = peer)
            return
        }
        try {
            store.write()
        } catch (error: PreferenceWriteException) {
            send(DefaultsDeviceMessage.Failure(key, suite, error.message.orEmpty()), to = peer)
            return
        }
        // The store's own change signal would also do, but not for a write that changed
        // nothing (the value was already there): the host still waits for its confirmation.
        scheduleRefresh(suite)
    }

    private fun watch(suite: String?) {
        if (!watched.add(suite)) return
        val store = catalog.store(suite) ?: return
        scope.launch { store.changes.collect { scheduleRefresh(suite) } }
    }

    /** A burst of writes (an app saving a form) becomes one snapshot. */
    private fun scheduleRefresh(suite: String?) {
        if (!refreshing.add(suite)) return
        scope.launch {
            delay(coalescing)
            refreshing.remove(suite)
            send(snapshot(suite))
        }
    }

    private suspend fun snapshot(suite: String?): DefaultsDeviceMessage.Snapshot {
        val entries = try {
            catalog.store(suite)?.entries().orEmpty()
        } catch (error: IOException) {
            Log.w(Lantern.LOG_TAG, "Lantern can't read the preferences \"${suite ?: "standard"}\": ${error.message}")
            emptyList()
        }
        val order = NaturalOrder()
        val sorted = entries.sortedWith(compareBy(order, DefaultsEntry::key))
        return DefaultsDeviceMessage.Snapshot(DefaultsSnapshot(suite, sorted, catalog.suiteNames()))
    }

    private suspend fun send(message: DefaultsDeviceMessage, to: PeerId? = null) {
        hub?.send(DefaultsChannel, message, to)
    }
}
