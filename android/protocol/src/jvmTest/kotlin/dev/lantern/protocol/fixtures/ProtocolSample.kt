//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol.fixtures

import dev.lantern.protocol.Envelope
import dev.lantern.protocol.PluginId
import dev.lantern.protocol.WireChannel
import kotlinx.io.bytestring.decodeToString
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.jsonObject

/**
 * One message built from Kotlin values, encoded the way the SDK and hosts encode it. Named
 * like its fixture file, so the two can be matched: `<plugin>.<host|device>.<case>[.<variant>]`.
 */
internal class ProtocolSample private constructor(
    plugin: PluginId,
    val direction: Direction,
    envelope: Envelope,
    variant: String?,
) {
    val encoded: JsonElement = Json.parseToJsonElement(envelope.body.decodeToString())

    /** The message's single top-level key. */
    val caseName: String = encoded.jsonObject.keys.single()

    val channelKey: String = "${plugin.rawValue}.${direction.wireName}"

    val name: String = listOfNotNull(channelKey, caseName, variant).joinToString(".")

    override fun toString(): String = name

    companion object {
        fun <H : Any> host(channel: WireChannel<H, *>, message: H, variant: String? = null) =
            ProtocolSample(channel.id, Direction.Host, channel.encodeHost(message), variant)

        fun <D : Any> device(channel: WireChannel<*, D>, message: D, variant: String? = null) =
            ProtocolSample(channel.id, Direction.Device, channel.encodeDevice(message), variant)
    }
}
