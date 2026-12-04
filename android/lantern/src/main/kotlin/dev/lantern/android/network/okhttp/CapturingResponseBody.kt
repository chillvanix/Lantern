//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network.okhttp

import dev.lantern.android.network.BodyCapture
import dev.lantern.android.network.BodyEnd
import java.io.IOException
import java.util.concurrent.atomic.AtomicBoolean
import okhttp3.MediaType
import okhttp3.ResponseBody
import okio.Buffer
import okio.BufferedSource
import okio.ForwardingSource
import okio.Source
import okio.buffer

/**
 * The response body the app reads, unchanged, with its first bytes kept for the transaction
 * as they stream past. The transaction ends when the app's reading does ([onEnd], called
 * once): the duration covers the whole download, as on iOS, and nothing is read ahead of
 * the app.
 */
internal class CapturingResponseBody(
    private val delegate: ResponseBody,
    private val capture: BodyCapture,
    private val onEnd: (BodyEnd) -> Unit,
) : ResponseBody() {
    private val source: BufferedSource by lazy { CapturingSource(delegate.source()).buffer() }
    private val hasEnded = AtomicBoolean(false)

    override fun contentType(): MediaType? = delegate.contentType()

    override fun contentLength(): Long = delegate.contentLength()

    override fun source(): BufferedSource = source

    private fun end(how: BodyEnd) {
        if (hasEnded.compareAndSet(false, true)) onEnd(how)
    }

    private inner class CapturingSource(delegate: Source) : ForwardingSource(delegate) {
        override fun read(sink: Buffer, byteCount: Long): Long {
            val read = try {
                super.read(sink, byteCount)
            } catch (error: IOException) {
                end(BodyEnd.Failed(error))
                throw error
            }
            if (read == -1L) {
                end(BodyEnd.Exhausted)
            } else {
                // The new bytes are the last `read` bytes of the sink.
                capture.append(read) { n -> sink.peek().apply { skip(sink.size - read) }.readByteArray(n.toLong()) }
            }
            return read
        }

        override fun close() {
            end(BodyEnd.ClosedEarly)
            super.close()
        }
    }
}
