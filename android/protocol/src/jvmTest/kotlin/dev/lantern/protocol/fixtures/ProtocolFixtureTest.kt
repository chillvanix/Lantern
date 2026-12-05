//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol.fixtures

import dev.lantern.protocol.FrameException
import dev.lantern.protocol.PlistValue
import dev.lantern.protocol.WireFrame
import dev.lantern.protocol.WireJson
import java.io.File
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertTrue
import kotlin.test.fail
import kotlinx.io.bytestring.decodeToString
import kotlinx.serialization.KSerializer
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonElement

/**
 * The Kotlin models against the golden fixtures in Tests/Fixtures/protocol, which the Swift
 * models are checked against too (docs/protocol.md §13). Each test checks every file and
 * reports every failure at once, so one run shows the whole picture.
 */
class ProtocolFixtureTest {
    // MARK: - Messages

    @Test
    fun decodingAFixtureAndEncodingItAgainLosesNothing() {
        assertTrue(Fixtures.messages.size >= 50, "Found only ${Fixtures.messages.size} fixtures in ${Fixtures.directory}")
        assertNoFailures(Fixtures.messages) { fixture ->
            val original = Json.parseToJsonElement(fixture.text)
            firstDifference(original, reencode(fixture.serializer, fixture.text))
        }
    }

    @Test
    fun encodingTheKotlinSamplesGivesTheFixtures() {
        assertNoFailures(ProtocolSamples.all) { sample ->
            firstDifference(Json.parseToJsonElement(Fixtures.message(sample.name).text), sample.encoded)
        }
    }

    @Test
    fun everyFixtureHasASampleAndEverySampleAFixture() {
        val fixtures = Fixtures.messages.map { it.name }.toSet()
        val samples = ProtocolSamples.all.map { it.name }
        assertEquals(samples.size, samples.toSet().size, "Sample names must be unique")
        assertEquals(emptySet(), fixtures - samples.toSet(), "Fixtures without a Kotlin sample")
        assertEquals(emptySet(), samples.toSet() - fixtures, "Kotlin samples without a fixture")
    }

    /** The case names come from the serializers themselves, so a new case can't go unnoticed. */
    @Test
    fun everyMessageCaseHasAFixture() {
        val covered = Fixtures.messages.groupBy({ "${it.plugin}.${it.direction.wireName}" }, { it.case }).mapValues { it.value.toSet() }
        val declared = Fixtures.channels.flatMap { channel ->
            listOf(
                "${channel.id.rawValue}.host" to channel.hostSerializer.caseNames(),
                "${channel.id.rawValue}.device" to channel.deviceSerializer.caseNames(),
            )
        }.toMap()
        assertEquals(declared, covered)
    }

    @Test
    fun everyKindOfTypedValueAppearsInAFixture() {
        val text = Fixtures.messages.joinToString("\n") { it.text }
        val missing = PlistValue.Kind.entries.filter { "\"type\" : \"${it.wireName}\"" !in text }
        assertEquals(emptyList(), missing)
    }

    // MARK: - Frames

    @Test
    fun everyFrameDecodesToItsJsonTwinAndReencodesByteForByte() {
        assertTrue(Fixtures.frames.isNotEmpty())
        assertNoFailures(Fixtures.frames) { file ->
            val bytes = file.readBytes()
            val length = WireFrame.payloadLength(bytes.copyOfRange(0, WireFrame.HEADER_SIZE))
            assertEquals(bytes.size - WireFrame.HEADER_SIZE, length, "${file.name}: length")
            val envelope = WireFrame.decode(bytes.copyOfRange(WireFrame.HEADER_SIZE, bytes.size))
            val twin = Fixtures.message(file.nameWithoutExtension)
            when {
                envelope.plugin.rawValue != twin.plugin -> "plugin ${envelope.plugin}, expected ${twin.plugin}"
                !WireFrame.encode(envelope).contentEquals(bytes) -> "re-encoding changed the bytes"
                else -> firstDifference(Json.parseToJsonElement(twin.text), Json.parseToJsonElement(envelope.body.decodeToString()))
            }
        }
    }

    @Test
    fun everyInvalidFrameIsRejected() {
        assertEquals(5, Fixtures.invalidFrames.size)
        for (file in Fixtures.invalidFrames) {
            // An app reading a host's frames has the lower limit; that fixture is meant for it.
            val maximum = if (file.name == "over-host-message-limit.bin") WireFrame.MAXIMUM_HOST_MESSAGE_LENGTH else WireFrame.MAXIMUM_LENGTH
            assertFailsWith<FrameException>(file.name) { readFrame(file, maximum) }
        }
    }

    // MARK: - Helpers

    private fun <T> reencode(serializer: KSerializer<T>, text: String): JsonElement =
        WireJson.encodeToJsonElement(serializer, WireJson.decodeFromString(serializer, text))

    private fun KSerializer<*>.caseNames(): Set<String> = (0 until descriptor.elementsCount).map(descriptor::getElementName).toSet()

    /** Reads one frame the way a receiver does: the header, then exactly the announced payload. */
    private fun readFrame(file: File, maximum: Int) {
        val bytes = file.readBytes()
        val length = WireFrame.payloadLength(bytes.copyOfRange(0, WireFrame.HEADER_SIZE), maximum)
        WireFrame.decode(bytes.copyOfRange(WireFrame.HEADER_SIZE, WireFrame.HEADER_SIZE + length))
    }

    /** Runs [check] on every item, then fails once with every difference it reported or threw. */
    private fun <T> assertNoFailures(items: List<T>, check: (T) -> String?) {
        val failures = items.mapNotNull { item ->
            val failure = try {
                check(item)
            } catch (error: Exception) {
                "threw $error"
            }
            failure?.let { "$item: $it" }
        }
        if (failures.isNotEmpty()) fail(failures.joinToString("\n", prefix = "${failures.size} of ${items.size} failed:\n"))
    }
}
