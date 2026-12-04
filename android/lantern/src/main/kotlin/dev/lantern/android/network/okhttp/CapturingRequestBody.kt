//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network.okhttp

import dev.lantern.android.network.BodyCapture
import dev.lantern.protocol.HttpBody
import java.io.IOException
import okhttp3.MediaType
import okhttp3.RequestBody
import okio.Buffer
import okio.BufferedSink
import okio.ForwardingSink
import okio.blackholeSink
import okio.buffer

/**
 * The app's request body, unchanged on its way out, with its first bytes kept for the
 * transaction as OkHttp writes it to the network: nothing is read twice or buffered whole.
 *
 * OkHttp writes a body again for a 307 or 308, or a retry; every write starts a fresh
 * capture, and [captured] holds the last complete one.
 */
internal class CapturingRequestBody(
    private val delegate: RequestBody,
    private val limit: Int,
) : RequestBody() {
    @Volatile
    var captured: HttpBody? = null
        private set

    @Volatile
    private var hasBeenWritten = false

    override fun contentType(): MediaType? = delegate.contentType()

    override fun contentLength(): Long = delegate.contentLength()

    override fun isOneShot(): Boolean = delegate.isOneShot()

    override fun isDuplex(): Boolean = delegate.isDuplex()

    override fun writeTo(sink: BufferedSink) {
        val capture = BodyCapture(limit)
        val tee = CapturingSink(sink, capture).buffer()
        delegate.writeTo(tee)
        // Hand the last buffered bytes on without closing: the sink belongs to OkHttp.
        tee.emit()
        captured = capture.toHttpBody(contentType()?.toString())
        hasBeenWritten = true
    }

    /**
     * Captures a body that never reached the network — a mocked request, or one that failed
     * before sending — by writing it nowhere. Only for a request that is over: a one-shot
     * body can't be written again after this.
     */
    fun captureUnsent(): HttpBody? {
        if (hasBeenWritten || isDuplex()) return captured
        try {
            blackholeSink().buffer().use { writeTo(it) }
        } catch (_: IOException) {
            // A one-shot body that a failed attempt had half read; there is nothing left to show.
        }
        return captured
    }

    /** Hands every byte to [delegate] and shows the first of them to [capture] on the way. */
    private class CapturingSink(delegate: BufferedSink, private val capture: BodyCapture) : ForwardingSink(delegate) {
        override fun write(source: Buffer, byteCount: Long) {
            capture.append(byteCount) { n -> source.peek().readByteArray(n.toLong()) }
            super.write(source, byteCount)
        }
    }
}
