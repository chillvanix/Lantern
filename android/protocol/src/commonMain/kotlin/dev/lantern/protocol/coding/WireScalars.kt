//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol.coding

import kotlin.io.encoding.Base64
import kotlin.math.floor
import kotlin.time.Duration
import kotlin.time.Duration.Companion.nanoseconds
import kotlin.time.Instant
import kotlin.uuid.Uuid
import kotlinx.io.bytestring.ByteString
import kotlinx.serialization.KSerializer
import kotlinx.serialization.SerializationException
import kotlinx.serialization.descriptors.PrimitiveKind
import kotlinx.serialization.descriptors.PrimitiveSerialDescriptor
import kotlinx.serialization.descriptors.SerialDescriptor
import kotlinx.serialization.encoding.Decoder
import kotlinx.serialization.encoding.Encoder
import kotlinx.serialization.json.JsonDecoder
import kotlinx.serialization.json.JsonElement
import kotlinx.serialization.json.JsonEncoder
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.longOrNull

// The scalar rules of docs/protocol.md §4.3 — the places where Swift's JSONEncoder, with
// the strategies in WireCoding, differs from kotlinx.serialization's defaults. Each rule is
// a pair of functions on JsonElement (used by PlistValue, which builds its JSON by hand)
// and a serializer that delegates to them (used by the @Serializable models).

internal fun Encoder.asWireEncoder(): JsonEncoder =
    this as? JsonEncoder ?: throw SerializationException("Lantern messages are encoded as JSON only")

internal fun Decoder.asWireDecoder(): JsonDecoder =
    this as? JsonDecoder ?: throw SerializationException("Lantern messages are decoded from JSON only")

private fun JsonElement.asPrimitive(what: String): JsonPrimitive =
    this as? JsonPrimitive ?: throw SerializationException("Expected $what, found $this")

// MARK: - Decimals

/** Swift's `nonConformingFloatEncodingStrategy`: the three values JSON has no number for. */
private const val NAN = "NaN"
private const val POSITIVE_INFINITY = "+Infinity"
private const val NEGATIVE_INFINITY = "-Infinity"

/** A decimal as the wire writes it: a JSON number, or one of three strings when it isn't finite. */
internal fun wireDecimal(value: Double): JsonPrimitive = when {
    value.isNaN() -> JsonPrimitive(NAN)
    value == Double.POSITIVE_INFINITY -> JsonPrimitive(POSITIVE_INFINITY)
    value == Double.NEGATIVE_INFINITY -> JsonPrimitive(NEGATIVE_INFINITY)
    else -> JsonPrimitive(value)
}

/** A `Float` keeps its own shortest form (`0.1`, not `0.10000000149011612`). */
internal fun wireDecimal(value: Float): JsonPrimitive =
    if (value.isFinite()) JsonPrimitive(value) else wireDecimal(value.toDouble())

internal fun JsonElement.toWireDouble(): Double {
    val primitive = asPrimitive("a decimal")
    if (primitive.isString) {
        return when (primitive.content) {
            NAN -> Double.NaN
            POSITIVE_INFINITY -> Double.POSITIVE_INFINITY
            NEGATIVE_INFINITY -> Double.NEGATIVE_INFINITY
            else -> throw SerializationException("Expected a decimal, found the string \"${primitive.content}\"")
        }
    }
    return primitive.doubleOrNull ?: throw SerializationException("Expected a decimal, found $primitive")
}

internal fun JsonElement.toWireFloat(): Float = toWireDouble().toFloat()

/** A `Double` field that may be NaN or ±Infinity. */
internal object WireDoubleSerializer : KSerializer<Double> {
    override val descriptor: SerialDescriptor = PrimitiveSerialDescriptor("dev.lantern.WireDouble", PrimitiveKind.DOUBLE)
    override fun serialize(encoder: Encoder, value: Double) = encoder.asWireEncoder().encodeJsonElement(wireDecimal(value))
    override fun deserialize(decoder: Decoder): Double = decoder.asWireDecoder().decodeJsonElement().toWireDouble()
}

// MARK: - Integers

/**
 * A 64-bit integer, read from the JSON text itself: never through a `Double`, which would
 * turn 2⁵³ + 1 into 2⁵³. Decimals and strings are refused, as Swift refuses them for `Int`.
 */
internal fun JsonElement.toWireLong(): Long {
    val primitive = asPrimitive("an integer")
    if (primitive.isString) throw SerializationException("Expected an integer, found the string \"${primitive.content}\"")
    return primitive.longOrNull ?: throw SerializationException("Expected an integer, found $primitive")
}

// MARK: - Dates

/** Swift's `.millisecondsSince1970`: whole milliseconds are written as an integer. */
internal fun wireDate(value: Instant): JsonPrimitive {
    val millis = value.toEpochMilliseconds()
    val remainder = value - Instant.fromEpochMilliseconds(millis)
    if (remainder == Duration.ZERO) return JsonPrimitive(millis)
    return JsonPrimitive(millis + remainder.inWholeNanoseconds / 1_000_000.0)
}

/** Accepts a fraction of a millisecond, which a Swift `Date` may carry. */
internal fun JsonElement.toWireDate(): Instant {
    val primitive = asPrimitive("a date")
    if (primitive.isString) throw SerializationException("Expected milliseconds since 1970, found \"${primitive.content}\"")
    primitive.longOrNull?.let { return Instant.fromEpochMilliseconds(it) }
    val millis = primitive.doubleOrNull ?: throw SerializationException("Expected milliseconds since 1970, found $primitive")
    val whole = floor(millis).toLong()
    return Instant.fromEpochMilliseconds(whole) + ((millis - whole) * 1_000_000).toLong().nanoseconds
}

internal object WireDateSerializer : KSerializer<Instant> {
    override val descriptor: SerialDescriptor = PrimitiveSerialDescriptor("dev.lantern.WireDate", PrimitiveKind.LONG)
    override fun serialize(encoder: Encoder, value: Instant) = encoder.asWireEncoder().encodeJsonElement(wireDate(value))
    override fun deserialize(decoder: Decoder): Instant = decoder.asWireDecoder().decodeJsonElement().toWireDate()
}

// MARK: - Binary data

/** Swift's `Data`: standard base64 with padding, no line breaks. */
internal fun wireData(value: ByteString): JsonPrimitive = JsonPrimitive(Base64.Default.encode(value.toByteArray()))

internal fun JsonElement.toWireData(): ByteString {
    val primitive = asPrimitive("base64 data")
    if (!primitive.isString) throw SerializationException("Expected base64 data, found $primitive")
    return try {
        ByteString(Base64.Default.decode(primitive.content))
    } catch (error: IllegalArgumentException) {
        throw SerializationException("Invalid base64 data: ${error.message}")
    }
}

internal object WireDataSerializer : KSerializer<ByteString> {
    override val descriptor: SerialDescriptor = PrimitiveSerialDescriptor("dev.lantern.WireData", PrimitiveKind.STRING)
    override fun serialize(encoder: Encoder, value: ByteString) = encoder.asWireEncoder().encodeJsonElement(wireData(value))
    override fun deserialize(decoder: Decoder): ByteString = decoder.asWireDecoder().decodeJsonElement().toWireData()
}

// MARK: - Identifiers

/** Swift's `UUID` writes uppercase hex; either case is accepted. */
internal object WireUuidSerializer : KSerializer<Uuid> {
    override val descriptor: SerialDescriptor = PrimitiveSerialDescriptor("dev.lantern.WireUuid", PrimitiveKind.STRING)

    override fun serialize(encoder: Encoder, value: Uuid) = encoder.encodeString(value.toString().uppercase())

    override fun deserialize(decoder: Decoder): Uuid {
        val text = decoder.decodeString()
        return try {
            Uuid.parse(text.lowercase())
        } catch (error: IllegalArgumentException) {
            throw SerializationException("Invalid UUID \"$text\": ${error.message}")
        }
    }
}
