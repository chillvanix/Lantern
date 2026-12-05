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
import okio.Sink
import okio.Timeout
import okio.buffer

/**
 * The app's request body, unchanged on its way out, with its first bytes kept for the
 * transaction as OkHttp writes it to the network: nothing is read twice or buffered whole.
 *
 * OkHttp writes a body again for a 307 or 308, or a retry; every write starts a fresh
 * capture, and [captured] holds the last one, as far as it got.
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
        try {
            val tee = CapturingSink(sink, capture).buffer()
            delegate.writeTo(tee)
            // Hand the last buffered bytes on without closing: the sink belongs to OkHttp.
            tee.emit()
        } finally {
            // Also when the write fails half way: the transaction shows what did go out.
            hasBeenWritten = true
            captured = capture.toHttpBody(contentType()?.toString(), expectedSize = contentLength())
        }
    }

    /**
     * Captures a body that never reached the network — a mocked request, or one that failed
     * before sending — by writing it to Lantern alone. Only for a request that is over: a
     * one-shot body can't be written again after this.
     *
     * The write stops as soon as the prefix is full, so a large upload that never went out is
     * not read to its end just to be counted; its size is then the one the body announces.
     * Never throws: it runs while a request is failing, and must not hide why it failed.
     */
    fun captureUnsent(): HttpBody? {
        if (hasBeenWritten || isDuplex()) return captured
        val capture = BodyCapture(limit)
        try {
            val sink = PrefixSink(capture).buffer()
            delegate.writeTo(sink)
            sink.emit()
        } catch (_: PrefixFull) {
            // Everything Lantern keeps is in; the rest stays unread.
        } catch (_: IOException) {
            // The body's own source failed; what came before it is still worth showing.
        } catch (_: IllegalStateException) {
            // A one-shot body that a failed attempt had already started to read.
        }
        captured = capture.toHttpBody(contentType()?.toString(), expectedSize = contentLength())
        return captured
    }

    /** Hands every byte to [delegate] and shows the first of them to [capture] on the way. */
    private class CapturingSink(delegate: BufferedSink, private val capture: BodyCapture) : ForwardingSink(delegate) {
        override fun write(source: Buffer, byteCount: Long) {
            capture.append(byteCount) { n -> source.peek().readByteArray(n.toLong()) }
            super.write(source, byteCount)
        }
    }

    /** Keeps the first bytes of a body that goes nowhere else, and stops the writer once it has them. */
    private class PrefixSink(private val capture: BodyCapture) : Sink {
        override fun write(source: Buffer, byteCount: Long) {
            if (capture.isFull) throw PrefixFull()
            capture.append(byteCount) { n -> source.peek().readByteArray(n.toLong()) }
            source.skip(byteCount)
        }

        override fun flush() = Unit

        override fun timeout(): Timeout = Timeout.NONE

        override fun close() = Unit
    }

    /** Ends [captureUnsent]'s write early; never leaves this class. */
    private class PrefixFull : IOException("Lantern has the prefix it keeps")
}
