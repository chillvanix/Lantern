//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol.coding

import kotlin.reflect.KClass
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.descriptors.buildClassSerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.buildJsonObject

/** One case of a message type: the JSON key it is written under, and how its values are coded. */
internal class MessageCase<T : Any>(
    val name: String,
    val type: KClass<T>,
    val serializer: KSerializer<T>,
)

internal inline fun <reified T : Any> messageCase(name: String, serializer: KSerializer<T>): MessageCase<T> =
    MessageCase(name, T::class, serializer)

/**
 * Writes a sealed message type the way Swift's synthesized `Codable` writes an enum, which
 * is what the wire is (docs/protocol.md §4.1): an object with exactly one key, the case
 * name, holding the case's associated values — `{"fetch":{"suite":"x"}}`, `{"clear":{}}`.
 *
 * kotlinx.serialization's own sealed-class format puts a `"type"` discriminator *inside*
 * the object instead, so every message type lists its cases here explicitly. Listing them
 * also keeps the wire names next to each other, where a reviewer can compare them with the
 * spec at a glance.
 */
internal open class MessageSerializer<T : Any>(
    serialName: String,
    private val cases: List<MessageCase<out T>>,
) : KSerializer<T> {
    private val casesByName = cases.associateBy { it.name }

    init {
        require(casesByName.size == cases.size) { "$serialName lists a case name twice" }
    }

    override val descriptor: SerialDescriptor = buildClassSerialDescriptor(serialName) {
        for (case in cases) element(case.name, case.serializer.descriptor, isOptional = true)
    }

    override fun serialize(encoder: Encoder, value: T) {
        val json = encoder.asWireEncoder()
        val case = cases.firstOrNull { it.type.isInstance(value) }
            ?: throw SerializationException("${value::class} is not a case of ${descriptor.serialName}")
        @Suppress("UNCHECKED_CAST") // `isInstance` just proved that `value` is a `case.type`.
        val body = json.json.encodeToJsonElement(case.serializer as KSerializer<T>, value)
        json.encodeJsonElement(buildJsonObject { put(case.name, body) })
    }

    override fun deserialize(decoder: Decoder): T {
        val json = decoder.asWireDecoder()
        val message = json.decodeJsonElement() as? JsonObject
            ?: throw SerializationException("A ${descriptor.serialName} must be a JSON object")
        val (name, body) = message.entries.singleOrNull()
            ?: throw SerializationException("A ${descriptor.serialName} has exactly one key; found ${message.keys}")
        val case = casesByName[name]
            ?: throw SerializationException("Unknown ${descriptor.serialName} case \"$name\"")
        return json.json.decodeFromJsonElement(case.serializer, body)
    }
}
