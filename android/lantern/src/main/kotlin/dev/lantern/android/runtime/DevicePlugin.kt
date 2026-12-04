//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import dev.lantern.protocol.Envelope
import dev.lantern.protocol.PluginId
import dev.lantern.protocol.WireChannel

/** One connected host, for as long as its connection lives. */
@JvmInline
internal value class PeerId(val value: Long)

/**
 * A device-side inspector: owns one channel and talks to hosts through a [Hub]. The Kotlin
 * counterpart of the Swift SDK's `DevicePlugin`, with the same lifecycle:
 *
 * ```
 * activate ─▶ (peerDidConnect · receive · peerDidDisconnect)* ─▶ deactivate
 * ```
 *
 * The runtime calls these one at a time, on its own confined dispatcher, and waits for each:
 * a plugin moves slow work (disk, the network) to [kotlinx.coroutines.Dispatchers.IO] or to
 * coroutines of its own, so that it never holds up the runtime.
 */
internal interface DevicePlugin {
    val id: PluginId

    /** Behaviour beyond the plugin itself that hosts may rely on (`AppInfo.capabilities`). */
    val capabilities: Set<String> get() = emptySet()

    /** Called once, before any host can connect. Start observing the app here. */
    suspend fun activate(hub: Hub)

    /** A host finished the handshake: send it the current state, to it alone. */
    suspend fun peerDidConnect(peer: PeerId)

    /** A frame for this plugin from a host that finished the handshake. */
    suspend fun receive(envelope: Envelope, from: PeerId)

    /** A host that finished the handshake went away; [isLast] when none are left. */
    suspend fun peerDidDisconnect(peer: PeerId, isLast: Boolean) = Unit

    /** Called once, when Lantern stops. Stop observing the app and release what [activate] took. */
    suspend fun deactivate()
}

/** What a plugin may do with the runtime: send messages and ask whether anyone listens. */
internal interface Hub {
    /** Whether any host has finished the handshake; when none has, a plugin can skip work. */
    suspend fun hasPeers(): Boolean

    /**
     * Sends to one host, or to every connected host when [to] is `null`. A broadcast reaches a
     * host still receiving its initial state only after that state, so a live update can
     * never be overwritten by older history.
     */
    suspend fun <D : Any> send(channel: WireChannel<*, D>, message: D, to: PeerId? = null)
}

/** The runtime's plugins by id, built once: their ids and capabilities go into `AppInfo`. */
internal class PluginRegistry(plugins: List<DevicePlugin>) {
    private val pluginsById: Map<PluginId, DevicePlugin> = plugins.associateBy { it.id }

    init {
        require(pluginsById.size == plugins.size) { "Two plugins share an id: ${plugins.map { it.id }}" }
    }

    val all: Collection<DevicePlugin> get() = pluginsById.values

    val ids: List<PluginId> = plugins.map { it.id }

    val capabilities: List<String> = plugins.flatMap { it.capabilities }.distinct().sorted()

    /** The plugin a frame is for, or `null` for a plugin this app doesn't have (the frame is ignored). */
    operator fun get(id: PluginId): DevicePlugin? = pluginsById[id]
}
