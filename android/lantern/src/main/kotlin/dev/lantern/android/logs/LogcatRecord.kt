//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import java.io.EOFException
import java.io.IOException
import java.io.InputStream
import kotlin.time.Instant

/**
 * One Logcat line as the log daemon stores it: a whole message, however many lines of text it
 * holds — a stack trace stays one record.
 *
 * @param priority Android's priority constant, `Log.VERBOSE` (2) to `Log.ASSERT` (7).
 */
internal data class LogcatRecord(
    val time: Instant,
    val pid: Int,
    val tid: Int,
    val priority: Int,
    val tag: String,
    val message: String,
)

/**
 * Reads `logcat -B` (binary) output: one `logger_entry` after another, as liblog defines it.
 *
 * Why binary and not one of the text formats: text puts every line of a multi-line message
 * under its own header, so a stack trace would have to be glued back together by guessing,
 * and the end of the last message would only be known when the next one arrives. A binary
 * record carries its exact length, so every record is complete the moment it is read.
 *
 * ```
 * u16 len · u16 hdr_size · i32 pid · u32 tid · u32 sec · u32 nsec · [u32 lid · u32 uid]   (little-endian)
 * payload (len bytes): u8 priority · tag NUL · message [NUL]
 * ```
 *
 * `hdr_size` says where the payload begins, so every header version (20 to 28 bytes so far)
 * reads the same way.
 */
internal class LogcatBinaryReader(private val input: InputStream) {
    private val header = ByteArray(MAXIMUM_HEADER_SIZE)

    /** The next record, or `null` at the end of the stream. Blocks until a whole record arrived. */
    fun next(): LogcatRecord? {
        if (!readFully(header, 0, 4, allowEndOfStream = true)) return null
        val payloadLength = header.u16(0)
        // Version 1 had padding where hdr_size is now: zero means its fixed 20 bytes.
        val headerSize = header.u16(2).takeIf { it != 0 } ?: MINIMUM_HEADER_SIZE
        if (headerSize !in MINIMUM_HEADER_SIZE..MAXIMUM_HEADER_SIZE || payloadLength > MAXIMUM_PAYLOAD) {
            throw IOException("Not a logcat record: header $headerSize bytes, payload $payloadLength bytes")
        }
        readFully(header, 4, headerSize - 4)
        val payload = ByteArray(payloadLength)
        readFully(payload, 0, payloadLength)
        return record(payload)
    }

    private fun record(payload: ByteArray): LogcatRecord {
        val tagEnd = payload.indexOf(0, from = 1)
        val messageEnd = payload.indexOf(0, from = tagEnd + 1)
        return LogcatRecord(
            time = Instant.fromEpochSeconds(header.u32(12), header.u32(16)),
            pid = header.i32(4),
            tid = header.i32(8),
            priority = if (payload.isEmpty()) 0 else payload[0].toInt(),
            tag = payload.decode(1, tagEnd),
            // Many apps end a message with a newline of their own; it means nothing here.
            message = payload.decode(tagEnd + 1, messageEnd).trimEnd('\n', '\r'),
        )
    }

    /** Fills `buffer[offset, offset + count)`; `false` only for a clean end before the first byte. */
    private fun readFully(buffer: ByteArray, offset: Int, count: Int, allowEndOfStream: Boolean = false): Boolean {
        var done = 0
        while (done < count) {
            val read = input.read(buffer, offset + done, count - done)
            if (read < 0) {
                if (done == 0 && allowEndOfStream) return false
                throw EOFException("Logcat stopped in the middle of a record")
            }
            done += read
        }
        return true
    }

    private companion object {
        /** `logger_entry` v1, the oldest header: len, padding, pid, tid, sec, nsec. */
        const val MINIMUM_HEADER_SIZE = 20

        /** Headers have grown by 4 bytes at a time; anything this large is not a header. */
        const val MAXIMUM_HEADER_SIZE = 100

        /** `LOGGER_ENTRY_MAX_PAYLOAD` is 4,068 bytes; leave room for a future, larger one. */
        const val MAXIMUM_PAYLOAD = 64 * 1024

        fun ByteArray.u16(at: Int): Int = (this[at].toInt() and 0xFF) or ((this[at + 1].toInt() and 0xFF) shl 8)

        fun ByteArray.i32(at: Int): Int = u16(at) or (u16(at + 2) shl 16)

        fun ByteArray.u32(at: Int): Long = i32(at).toLong() and 0xFFFF_FFFFL

        /** The index of [byte] at or after [from], or the size when there is none (a message cut short). */
        fun ByteArray.indexOf(byte: Byte, from: Int): Int {
            for (index in from until size) if (this[index] == byte) return index
            return size
        }

        fun ByteArray.decode(from: Int, to: Int): String =
            if (from >= to) "" else String(this, from, to - from, Charsets.UTF_8)
    }
}
