//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import dev.lantern.protocol.coding.asWireDecoder
import dev.lantern.protocol.coding.asWireEncoder
import dev.lantern.protocol.coding.toWireData
import dev.lantern.protocol.coding.toWireDate
import dev.lantern.protocol.coding.toWireDouble
import dev.lantern.protocol.coding.toWireFloat
import dev.lantern.protocol.coding.toWireLong
import dev.lantern.protocol.coding.wireData
import dev.lantern.protocol.coding.wireDate
import dev.lantern.protocol.coding.wireDecimal
import kotlin.time.Instant
import kotlinx.io.bytestring.ByteString
import kotlinx.serialization.KSerializer
import kotlinx.serialization.Serializable
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.descriptors.buildClassSerialDescriptor
import kotlinx.serialization.descriptors.element
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject

/**
 * A typed preference value: everything `UserDefaults`, `SharedPreferences` and DataStore can
 * store, keeping `Bool`, `Int`, `Long`, `Float` and `Double` apart — a preference must go
 * back with exactly the type it had (docs/protocol.md §5).
 *
 * On the wire it is `{"type": "<kind>", "value": <value>}`. The name comes from iOS, where
 * every stored value is a property list. [Long], [Float] and [StringSet] are Android's
 * own kinds; [Date], [Array] and [Dictionary] are Apple's only.
 */
@Serializable(with = PlistValueSerializer::class)
public sealed interface PlistValue {
    public val kind: Kind

    public data class String(public val value: kotlin.String) : PlistValue {
        override val kind: Kind get() = Kind.String
    }

    /** The platform's everyday integer: 64-bit on Apple platforms, a 32-bit `Int` on Android. */
    public data class Integer(public val value: kotlin.Long) : PlistValue {
        override val kind: Kind get() = Kind.Integer
    }

    public data class Double(public val value: kotlin.Double) : PlistValue {
        override val kind: Kind get() = Kind.Double
    }

    public data class Bool(public val value: Boolean) : PlistValue {
        override val kind: Kind get() = Kind.Bool
    }

    public data class Date(public val value: Instant) : PlistValue {
        override val kind: Kind get() = Kind.Date
    }

    public data class Data(public val value: ByteString) : PlistValue {
        override val kind: Kind get() = Kind.Data
    }

    public data class Array(public val values: List<PlistValue>) : PlistValue {
        override val kind: Kind get() = Kind.Array
    }

    public data class Dictionary(public val values: Map<kotlin.String, PlistValue>) : PlistValue {
        override val kind: Kind get() = Kind.Dictionary
    }

    /** Android's 64-bit `Long` preference. */
    public data class Long(public val value: kotlin.Long) : PlistValue {
        override val kind: Kind get() = Kind.Long
    }

    /** Android's 32-bit `Float` preference, the only decimal `SharedPreferences` stores. */
    public data class Float(public val value: kotlin.Float) : PlistValue {
        override val kind: Kind get() = Kind.Float
    }

    /** Android's `Set<String>` preference, sorted: a set has no order of its own. */
    public data class StringSet(public val values: List<kotlin.String>) : PlistValue {
        override val kind: Kind get() = Kind.StringSet

        public companion object {
            public fun of(values: Set<kotlin.String>): StringSet = StringSet(values.sorted())
        }
    }

    /** The `"type"` of a value on the wire. */
    public enum class Kind(public val wireName: kotlin.String) {
        String("string"),
        Integer("integer"),
        Double("double"),
        Bool("bool"),
        Date("date"),
        Data("data"),
        Array("array"),
        Dictionary("dictionary"),
        Long("long"),
        Float("float"),
        StringSet("stringSet"),
        ;

        public companion object {
            public fun fromWireName(name: kotlin.String): Kind? = entries.firstOrNull { it.wireName == name }
        }
    }
}

/** `{"type","value"}`, with the scalar rules of docs/protocol.md §4.3 for each kind. */
internal object PlistValueSerializer : KSerializer<PlistValue> {
    private const val TYPE = "type"
    private const val VALUE = "value"

    override val descriptor: SerialDescriptor = buildClassSerialDescriptor("dev.lantern.PlistValue") {
        element<String>(TYPE)
        element<JsonElement>(VALUE)
    }

    override fun serialize(encoder: Encoder, value: PlistValue) {
        encoder.asWireEncoder().encodeJsonElement(toJson(value))
    }

    override fun deserialize(decoder: Decoder): PlistValue = fromJson(decoder.asWireDecoder().decodeJsonElement())

    private fun toJson(value: PlistValue): JsonObject = buildJsonObject {
        put(TYPE, JsonPrimitive(value.kind.wireName))
        put(VALUE, valueToJson(value))
    }

    private fun valueToJson(value: PlistValue): JsonElement = when (value) {
        is PlistValue.String -> JsonPrimitive(value.value)
        is PlistValue.Integer -> JsonPrimitive(value.value)
        is PlistValue.Double -> wireDecimal(value.value)
        is PlistValue.Bool -> JsonPrimitive(value.value)
        is PlistValue.Date -> wireDate(value.value)
        is PlistValue.Data -> wireData(value.value)
        is PlistValue.Array -> JsonArray(value.values.map(::toJson))
        is PlistValue.Dictionary -> JsonObject(value.values.mapValues { (_, child) -> toJson(child) })
        is PlistValue.Long -> JsonPrimitive(value.value)
        is PlistValue.Float -> wireDecimal(value.value)
        is PlistValue.StringSet -> JsonArray(value.values.map(::JsonPrimitive))
    }

    private fun fromJson(element: JsonElement): PlistValue {
        val value = element as? JsonObject ?: throw SerializationException("A typed value is an object, found $element")
        val typeName = (value[TYPE] as? JsonPrimitive)?.takeIf { it.isString }?.content
            ?: throw SerializationException("A typed value needs a string \"$TYPE\"")
        val kind = PlistValue.Kind.fromWireName(typeName) ?: throw SerializationException("Unknown value type \"$typeName\"")
        val content = value[VALUE] ?: throw SerializationException("A typed value needs a \"$VALUE\"")
        return when (kind) {
            PlistValue.Kind.String -> PlistValue.String(content.toText())
            PlistValue.Kind.Integer -> PlistValue.Integer(content.toWireLong())
            PlistValue.Kind.Double -> PlistValue.Double(content.toWireDouble())
            PlistValue.Kind.Bool -> PlistValue.Bool(content.toBool())
            PlistValue.Kind.Date -> PlistValue.Date(content.toWireDate())
            PlistValue.Kind.Data -> PlistValue.Data(content.toWireData())
            PlistValue.Kind.Array -> PlistValue.Array(content.toArray().map(::fromJson))
            PlistValue.Kind.Dictionary -> PlistValue.Dictionary(content.toObject().mapValues { (_, child) -> fromJson(child) })
            PlistValue.Kind.Long -> PlistValue.Long(content.toWireLong())
            PlistValue.Kind.Float -> PlistValue.Float(content.toWireFloat())
            PlistValue.Kind.StringSet -> PlistValue.StringSet(content.toArray().map { it.toText() })
        }
    }

    private fun JsonElement.toText(): String =
        (this as? JsonPrimitive)?.takeIf { it.isString }?.content ?: throw SerializationException("Expected a string, found $this")

    /** `true`/`false` only: unlike many JSON libraries, Swift doesn't read `1` as `true`. */
    private fun JsonElement.toBool(): Boolean =
        (this as? JsonPrimitive)?.takeUnless { it.isString }?.booleanOrNull
            ?: throw SerializationException("Expected true or false, found $this")

    private fun JsonElement.toArray(): JsonArray = this as? JsonArray ?: throw SerializationException("Expected an array, found $this")

    private fun JsonElement.toObject(): JsonObject = this as? JsonObject ?: throw SerializationException("Expected an object, found $this")
}
