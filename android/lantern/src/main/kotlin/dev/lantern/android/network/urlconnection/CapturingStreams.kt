//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network.urlconnection

import dev.lantern.android.network.BodyCapture
import dev.lantern.android.network.BodyEnd
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The request body stream the app writes, passed on to [delegate] unchanged, with its first
 * bytes kept for the transaction. [delegate] is a stream that discards everything when a
 * mock answers the request.
 */
internal class CapturingOutputStream(
    private val delegate: OutputStream,
    private val capture: BodyCapture,
) : OutputStream() {
    override fun write(byte: Int) {
        delegate.write(byte)
        capture.append(byteArrayOf(byte.toByte()))
    }

    override fun write(bytes: ByteArray, offset: Int, length: Int) {
        delegate.write(bytes, offset, length)
        capture.append(bytes, offset, length)
    }

    override fun flush() {
        delegate.flush()
    }

    override fun close() {
        delegate.close()
    }

    /** Where a mocked request's body goes: it is captured, then dropped. */
    object Discarding : OutputStream() {
        override fun write(byte: Int) = Unit

        override fun write(bytes: ByteArray, offset: Int, length: Int) = Unit
    }
}

/**
 * The response body stream the app reads, unchanged, with its first bytes kept for the
 * transaction. [onEnd] is called once, when the reading ends: at the last byte, on a
 * failure, or when the app closes the stream early.
 *
 * Extends [InputStream] rather than `FilterInputStream` on purpose: the inherited `skip`
 * then reads through [read], so skipped bytes are counted and captured too.
 */
internal class CapturingInputStream(
    private val delegate: InputStream,
    private val capture: BodyCapture,
    private val onEnd: (BodyEnd) -> Unit,
) : InputStream() {
    private val hasEnded = AtomicBoolean(false)

    override fun read(): Int {
        val byte = reading { delegate.read() }
        if (byte == -1) end(BodyEnd.Exhausted) else capture.append(byteArrayOf(byte.toByte()))
        return byte
    }

    override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
        val count = reading { delegate.read(bytes, offset, length) }
        when {
            count == -1 -> end(BodyEnd.Exhausted)
            count > 0 -> capture.append(bytes, offset, count)
        }
        return count
    }

    override fun available(): Int = delegate.available()

    override fun close() {
        end(BodyEnd.ClosedEarly)
        delegate.close()
    }

    private inline fun reading(read: () -> Int): Int = try {
        read()
    } catch (error: IOException) {
        end(BodyEnd.Failed(error))
        throw error
    }

    private fun end(how: BodyEnd) {
        if (hasEnded.compareAndSet(false, true)) onEnd(how)
    }
}
