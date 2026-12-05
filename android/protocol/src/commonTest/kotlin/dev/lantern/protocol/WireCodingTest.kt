//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.microseconds
import kotlin.time.Instant
import kotlinx.serialization.SerializationException

/** The places where the wire's JSON differs from kotlinx.serialization's defaults (docs/protocol.md §4). */
class WireCodingTest {
    private fun decodeValue(json: String): PlistValue = WireJson.decodeFromString(PlistValue.serializer(), json)

    private fun encodeValue(value: PlistValue): String = WireJson.encodeToString(PlistValue.serializer(), value)

    @Test
    fun aMessageIsAnObjectWithOneKey() {
        assertEquals("""{"fetch":{}}""", WireJson.encodeToString(DefaultsHostMessage.serializer(), DefaultsHostMessage.Fetch()))
        assertEquals("""{"clear":{}}""", WireJson.encodeToString(NetworkHostMessage.serializer(), NetworkHostMessage.Clear))
        assertFailsWith<SerializationException> {
            WireJson.decodeFromString(LogsHostMessage.serializer(), """{"clear":{},"other":{}}""")
        }
        assertFailsWith<SerializationException> { WireJson.decodeFromString(LogsHostMessage.serializer(), """{"shout":{}}""") }
    }

    @Test
    fun unknownKeysAndExplicitNullsAreAccepted() {
        val message = WireJson.decodeFromString(DefaultsHostMessage.serializer(), """{"fetch":{"suite":null,"fromTheFuture":1}}""")
        assertEquals(DefaultsHostMessage.Fetch(suite = null), message)
    }

    @Test
    fun nonFiniteDecimalsAreStrings() {
        assertEquals("""{"type":"double","value":"NaN"}""", encodeValue(PlistValue.Double(Double.NaN)))
        assertEquals("""{"type":"float","value":"-Infinity"}""", encodeValue(PlistValue.Float(Float.NEGATIVE_INFINITY)))
        assertEquals(PlistValue.Double(Double.POSITIVE_INFINITY), decodeValue("""{"type":"double","value":"+Infinity"}"""))
        assertFailsWith<SerializationException> { decodeValue("""{"type":"double","value":"Infinity"}""") }
    }

    @Test
    fun aFloatKeepsItsShortestForm() {
        assertEquals("""{"type":"float","value":0.1}""", encodeValue(PlistValue.Float(0.1f)))
    }

    @Test
    fun integersAreExactAndNeverBooleansOrDecimals() {
        assertEquals(PlistValue.Long(9_007_199_254_740_993), decodeValue("""{"type":"long","value":9007199254740993}"""))
        assertFailsWith<SerializationException> { decodeValue("""{"type":"integer","value":1.5}""") }
        assertFailsWith<SerializationException> { decodeValue("""{"type":"integer","value":"1"}""") }
        assertFailsWith<SerializationException> { decodeValue("""{"type":"bool","value":1}""") }
    }

    @Test
    fun datesAreMillisecondsAndAcceptAFraction() {
        val date = Instant.fromEpochMilliseconds(1_796_377_260_000)
        assertEquals("""{"type":"date","value":1796377260000}""", encodeValue(PlistValue.Date(date)))
        assertEquals(PlistValue.Date(date + 500.microseconds), decodeValue("""{"type":"date","value":1796377260000.5}"""))
    }

    @Test
    fun uuidsAreWrittenUppercaseAndReadInEitherCase() {
        val lower = """{"_0":{"id":"c0000000-0000-4000-8000-00000000000a","payloadJSON":"{}"}}"""
        val delivery = WireJson.decodeFromString(PushHostMessage.Deliver.serializer(), lower)
        assertTrue("C0000000-0000-4000-8000-00000000000A" in WireJson.encodeToString(PushHostMessage.Deliver.serializer(), delivery))
    }

    @Test
    fun anUnknownValueTypeIsRefused() {
        assertFailsWith<SerializationException> { decodeValue("""{"type":"uuid","value":"x"}""") }
    }
}
