//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import android.util.Log
import java.io.ByteArrayOutputStream
import kotlin.time.Instant

/** Logcat records as `logcat -B` writes them, for tests of everything that reads them. */
internal object LogcatBytes {
    /**
     * One `logger_entry`, with a header of [headerSize] bytes: 28 is today's v4 header, 20 the
     * v1 one, whose `hdr_size` field is padding and therefore 0.
     */
    fun encode(record: LogcatRecord, headerSize: Int = 28, terminated: Boolean = true): ByteArray {
        val payload = ByteArrayOutputStream().apply {
            write(record.priority)
            write(record.tag.encodeToByteArray())
            write(0)
            write(record.message.encodeToByteArray())
            if (terminated) write(0)
        }.toByteArray()
        val header = ByteArrayOutputStream().apply {
            u16(payload.size)
            u16(if (headerSize == 20) 0 else headerSize)
            u32(record.pid.toLong())
            u32(record.tid.toLong())
            u32(record.time.epochSeconds)
            u32(record.time.nanosecondsOfSecond.toLong())
            repeat((headerSize - 20) / 4) { u32(0) } // lid, uid, …
        }.toByteArray()
        return header + payload
    }

    fun encode(records: List<LogcatRecord>): ByteArray =
        records.fold(ByteArray(0)) { bytes, record -> bytes + encode(record) }

    private fun ByteArrayOutputStream.u16(value: Int) {
        write(value and 0xFF)
        write((value shr 8) and 0xFF)
    }

    private fun ByteArrayOutputStream.u32(value: Long) {
        u16((value and 0xFFFF).toInt())
        u16(((value shr 16) and 0xFFFF).toInt())
    }
}

/** A record at [millis] milliseconds since 1970, in process 42. */
internal fun logcatRecord(
    message: String,
    millis: Long = 1_000,
    tag: String = "Menu",
    priority: Int = Log.INFO,
    tid: Int = 7,
): LogcatRecord = LogcatRecord(Instant.fromEpochMilliseconds(millis), pid = 42, tid = tid, priority = priority, tag = tag, message = message)
