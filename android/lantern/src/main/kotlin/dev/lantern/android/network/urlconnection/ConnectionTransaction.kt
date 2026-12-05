//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network.urlconnection

import dev.lantern.android.network.BodyCapture
import dev.lantern.android.network.BodyEnd
import dev.lantern.android.network.NetworkRecorder
import dev.lantern.android.network.finishReading
import dev.lantern.android.support.UnreachableWatcher
import dev.lantern.protocol.HttpBody
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.time.Instant
import kotlin.uuid.Uuid

/**
 * The transaction of one recorded `HttpURLConnection`, from the request the app committed to
 * until it ends: what the connection records, kept apart from the connection so that it can
 * still end after the app has let go of it.
 *
 * It ends once, by whichever comes first:
 * - the response's end, when there is no body or the app reads it to its last byte, fails
 *   reading it, or closes it ([finishBody]); a mock's at once ([complete]);
 * - a failure before the response ([fail]);
 * - [disconnect]: a request with no response yet, or a body read half way, is cancelled;
 * - the app letting go of the connection without any of these, which is common when it only
 *   checks a status (`if (code != 200) return`). iOS always ends a row, so here the garbage
 *   collector's notice that the connection became unreachable ends it too ([watch]). The row
 *   then ends when its response arrived, the last moment Lantern knows the app was involved,
 *   not when the collector happened to run.
 *
 * Threads: the app drives a connection from one thread, but a disconnect may come from
 * another and the collector's notice comes from Lantern's own; the state they share is
 * volatile, and [hasEnded] decides which of them ends the transaction.
 */
internal class ConnectionTransaction(
    private val recorder: NetworkRecorder,
    val id: Uuid,
    /** Read when committing: the platform's connection hides request headers once connected. */
    private val requestContentType: String?,
) {
    /** A response body the app has started to read and not finished. */
    private class BodyInProgress(val capture: BodyCapture, val contentType: String?, val expectedSize: Long)

    private val hasEnded = AtomicBoolean(false)

    @Volatile
    private var requestBody: BodyCapture? = null

    @Volatile
    private var respondedAt: Instant? = null

    @Volatile
    private var bodyInProgress: BodyInProgress? = null

    @Volatile
    private var unreachableWatch: UnreachableWatcher.Watch? = null

    val hasResponse: Boolean get() = respondedAt != null

    /**
     * Ends this transaction once [connection] has become unreachable, if nothing else has
     * ended it by then. Anything the app may still read from must keep [connection]
     * reachable: the body streams do, through the connection they report to.
     */
    fun watch(connection: Any) {
        unreachableWatch = UnreachableWatcher.watch(connection, ::abandon)
    }

    /** Where the app's request body is kept as the app writes it. */
    fun captureRequestBody(): BodyCapture = BodyCapture(recorder.maximumBodySize).also { requestBody = it }

    /**
     * The response's status and headers arrived; the request body was complete by then. A row
     * that a disconnect has ended already keeps that end.
     */
    fun receive(statusCode: Int, headers: Iterable<Pair<String, String>>, finalUrl: String? = null) {
        if (!hasEnded.get()) {
            recordRequestBody()
            recorder.receive(id, statusCode, headers, finalUrl)
        }
        respondedAt = recorder.now()
    }

    /** Where the response body is kept as the app reads it; [finishBody] ends the transaction. */
    fun captureResponseBody(contentType: String?, expectedSize: Long): BodyCapture {
        val body = BodyInProgress(BodyCapture(recorder.maximumBodySize), contentType, expectedSize)
        bodyInProgress = body
        return body.capture
    }

    /** The app's reading of the response body ended, [end] telling how. */
    fun finishBody(end: BodyEnd, wasCancelled: Boolean) = ending {
        val body = bodyInProgress ?: return@ending
        recorder.finishReading(id, body.capture, body.contentType, body.expectedSize, end, wasCancelled)
    }

    /** The response is complete, with [body] when it had one. */
    fun complete(body: HttpBody? = null) = ending {
        recorder.finish(id, body)
    }

    /** The request failed before its response. */
    fun fail(description: String) = ending {
        recordRequestBody()
        recorder.finish(id, body = null, failure = description)
    }

    /** The app disconnected, which is how an `HttpURLConnection` is cancelled. */
    fun disconnect() = endEarly(isCancelling = true, endDate = recorder.now())

    /** The app let go of the connection without ending its transaction. */
    private fun abandon() = endEarly(isCancelling = false, endDate = respondedAt ?: recorder.now())

    /**
     * Ends a transaction that had not reached its end. Without a response the request never
     * completed, so it is cancelled either way; a body read half way is cancelled only by a
     * disconnect, and otherwise completes with the size the response announced.
     */
    private fun endEarly(isCancelling: Boolean, endDate: Instant) = ending {
        val body = bodyInProgress
        when {
            !hasResponse -> {
                recordRequestBody()
                recorder.finish(id, body = null, failure = NetworkRecorder.CANCELLED, endDate = endDate)
            }
            body != null -> recorder.finishReading(
                id, body.capture, body.contentType, body.expectedSize, BodyEnd.ClosedEarly, isCancelling, endDate,
            )
            else -> recorder.finish(id, body = null, endDate = endDate)
        }
    }

    private fun recordRequestBody() {
        recorder.recordRequestBody(id, requestBody?.toHttpBody(requestContentType))
    }

    /** Runs [end] if the transaction hasn't ended yet, and releases the watch on the connection. */
    private inline fun ending(end: () -> Unit) {
        if (!hasEnded.compareAndSet(false, true)) return
        unreachableWatch?.cancel()
        end()
    }
}
