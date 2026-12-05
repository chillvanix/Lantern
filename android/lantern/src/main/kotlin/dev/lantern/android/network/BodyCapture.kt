//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import dev.lantern.protocol.HttpBody
import java.io.ByteArrayOutputStream
import kotlinx.io.bytestring.ByteString

/**
 * Keeps the first [limit] bytes of a body as it streams past and counts the rest.
 *
 * This is how Android meets the Swift SDK's memory bound. iOS spools large uploads to a
 * temporary file because its `URLProtocol` must drain a request body before sending it again
 * itself. Lantern on Android never sends a body itself: it watches the bytes on their way
 * between the app and its HTTP stack, so a 2 GB upload costs [limit] bytes of memory and no
 * disk at all.
 *
 * Synchronized, because an app may close a body on one thread (cancelling) while another
 * thread still reads it.
 */
internal class BodyCapture(private val limit: Int) {
    private val prefix = ByteArrayOutputStream()

    /** Every byte seen, kept or not. */
    var size: Long = 0
        @Synchronized get
        private set

    /** Whether the prefix has all the bytes it keeps: what follows is only counted. */
    val isFull: Boolean
        @Synchronized get() = prefix.size() >= limit

    /**
     * Counts [byteCount] more bytes. [copyPrefix] is called only while the prefix has room,
     * and is asked for the first `n` of the new bytes, so a stream that has filled the
     * prefix costs a counter increment per read.
     */
    @Synchronized
    fun append(byteCount: Long, copyPrefix: (n: Int) -> ByteArray) {
        if (byteCount <= 0) return
        val room = limit - prefix.size()
        if (room > 0) prefix.write(copyPrefix(minOf(room.toLong(), byteCount).toInt()))
        size += byteCount
    }

    fun append(bytes: ByteArray, offset: Int = 0, count: Int = bytes.size) {
        append(count.toLong()) { n -> bytes.copyOfRange(offset, offset + n) }
    }

    /**
     * What a transaction records: the prefix, and the full size so that a host can tell the
     * body was cut. `null` for a body with no bytes, like the Swift SDK's.
     *
     * @param expectedSize the size the body announced, when a reader stopped before its end:
     *   the transaction then says the body was larger than what Lantern saw.
     */
    @Synchronized
    fun toHttpBody(contentType: String?, expectedSize: Long = -1): HttpBody? {
        val totalSize = maxOf(size, expectedSize)
        if (totalSize <= 0) return null
        return HttpBody(ByteString(prefix.toByteArray()), totalSize, contentType)
    }

    companion object {
        /** A body that is all in memory already, like a mock rule's. */
        fun of(bytes: ByteArray, limit: Int): BodyCapture = BodyCapture(limit).apply { append(bytes) }
    }
}
