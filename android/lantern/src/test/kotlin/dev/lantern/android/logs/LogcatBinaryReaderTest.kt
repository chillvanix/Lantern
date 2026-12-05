//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import android.util.Log
import java.io.ByteArrayInputStream
import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.time.Instant

/** `logcat -B` output, record by record, whatever the header version and however it arrives. */
class LogcatBinaryReaderTest {
    @Test
    fun readsEveryFieldOfARecord() {
        val record = LogcatRecord(Instant.fromEpochSeconds(1_764_000_000, 123_456_789), pid = 4_321, tid = 4_330, Log.WARN, "Checkout", "Card declined")

        assertEquals(record, reader(LogcatBytes.encode(record)).next())
    }

    @Test
    fun aMultiLineMessageIsOneRecord() {
        val stackTrace = "Payment failed\njava.lang.IllegalStateException: card_declined\n\tat Checkout.pay(Checkout.kt:12)"

        assertEquals(stackTrace, reader(LogcatBytes.encode(logcatRecord(stackTrace))).next()?.message)
    }

    @Test
    fun readsRecordsOneAfterAnotherAndThenTheEnd() {
        val records = listOf(logcatRecord("one"), logcatRecord("two", millis = 2_000), logcatRecord("three", millis = 3_000))
        val reader = reader(LogcatBytes.encode(records))

        assertEquals(records, List(3) { reader.next() })
        assertNull(reader.next())
    }

    @Test
    fun readsTheOldHeaderWhoseSizeFieldIsPadding() {
        val record = logcatRecord("from an old device")

        assertEquals(record, reader(LogcatBytes.encode(record, headerSize = 20)).next())
    }

    @Test
    fun skipsHeaderFieldsItDoesNotKnow() {
        val record = logcatRecord("from a newer device")

        assertEquals(record, reader(LogcatBytes.encode(record, headerSize = 36)).next())
    }

    @Test
    fun aMessageWithoutItsTerminatorStillReads() {
        val record = logcatRecord("cut short")

        assertEquals("cut short", reader(LogcatBytes.encode(record, terminated = false)).next()?.message)
    }

    @Test
    fun dropsTheNewlineAnAppEndedItsMessageWith() {
        assertEquals("txSpeed: 1", reader(LogcatBytes.encode(logcatRecord("txSpeed: 1\n"))).next()?.message)
    }

    @Test
    fun keepsTextThatIsNotValidUtf8Readable() {
        val bytes = LogcatBytes.encode(logcatRecord("ab"))
        bytes[bytes.size - 2] = 0xC3.toByte() // a lead byte with nothing after it

        assertEquals("a�", reader(bytes).next()?.message)
    }

    /** A pipe hands over whatever it has; a record split across reads is still one record. */
    @Test
    fun aRecordArrivingByteByByteIsWhole() {
        val record = logcatRecord("slowly")
        val trickle = object : InputStream() {
            private val bytes = ByteArrayInputStream(LogcatBytes.encode(record))

            override fun read(): Int = bytes.read()

            override fun read(buffer: ByteArray, offset: Int, length: Int): Int = bytes.read(buffer, offset, minOf(length, 1))
        }

        assertEquals(record, LogcatBinaryReader(trickle).next())
    }

    @Test
    fun aStreamEndingInsideARecordIsAnError() {
        val bytes = LogcatBytes.encode(logcatRecord("interrupted"))

        assertFailsWith<EOFException> { reader(bytes.copyOf(bytes.size - 3)).next() }
    }

    @Test
    fun bytesThatAreNotARecordAreAnError() {
        val garbage = "Not binary logcat output".encodeToByteArray()

        assertFailsWith<IOException> { reader(garbage).next() }
    }

    private fun reader(bytes: ByteArray) = LogcatBinaryReader(ByteArrayInputStream(bytes))
}
