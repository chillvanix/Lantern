//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import kotlin.jvm.JvmInline
import kotlinx.io.bytestring.ByteString
import kotlinx.io.bytestring.decodeToString
import kotlinx.io.bytestring.encodeToByteString
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable

/**
 * Identifies the plugin a message belongs to. Open-ended, so a string rather than an
 * enum: a newer SDK can ship a plugin a host doesn't know yet, and the host ignores its
 * frames.
 */
@Serializable
@JvmInline
public value class PluginId(public val rawValue: String) {
    override fun toString(): String = rawValue

    public companion object {
        public val App: PluginId = PluginId("app")
        public val Defaults: PluginId = PluginId("defaults")
        public val Network: PluginId = PluginId("network")
        public val Logs: PluginId = PluginId("logs")
        public val Files: PluginId = PluginId("files")
        public val Push: PluginId = PluginId("push")
    }
}

/**
 * A typed message pair for one plugin: what a host sends ([H]) and what the app answers
 * ([D]). Each channel is a singleton (`AppChannel`, `DefaultsChannel`, …) that knows its
 * plugin id and how to code both message types.
 */
public abstract class WireChannel<H : Any, D : Any>(
    public val id: PluginId,
    public val hostSerializer: KSerializer<H>,
    public val deviceSerializer: KSerializer<D>,
) {
    public fun encodeHost(message: H): Envelope = Envelope(id, WireJson.encodeToString(hostSerializer, message).encodeToByteString())
    public fun encodeDevice(message: D): Envelope = Envelope(id, WireJson.encodeToString(deviceSerializer, message).encodeToByteString())

    /**
     * @throws kotlinx.serialization.SerializationException when the body isn't one of this channel's host messages.
     * @throws IllegalArgumentException when the envelope is for another plugin.
     */
    public fun decodeHost(envelope: Envelope): H = WireJson.decodeFromString(hostSerializer, envelope.bodyText())

    /**
     * @throws kotlinx.serialization.SerializationException when the body isn't one of this channel's device messages.
     * @throws IllegalArgumentException when the envelope is for another plugin.
     */
    public fun decodeDevice(envelope: Envelope): D = WireJson.decodeFromString(deviceSerializer, envelope.bodyText())

    private fun Envelope.bodyText(): String {
        require(plugin == id) { "A $plugin frame can't hold a ${id.rawValue} message" }
        return body.decodeToString()
    }
}

/** What travels in one frame: a plugin id and one JSON message of that plugin's channel. */
public data class Envelope(
    public val plugin: PluginId,
    public val body: ByteString,
)
