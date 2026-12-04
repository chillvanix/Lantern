//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network.urlconnection

import dev.lantern.android.network.BodyCapture
import dev.lantern.android.network.BodyEnd
import dev.lantern.android.network.MockDelay
import dev.lantern.android.network.NetworkCapture
import dev.lantern.android.network.NetworkRecorder
import dev.lantern.android.network.describeFailure
import dev.lantern.android.network.finishReading
import dev.lantern.protocol.MockRule
import java.io.ByteArrayInputStream
import java.io.FileNotFoundException
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.HttpURLConnection
import java.net.ProtocolException
import java.net.URL
import java.security.Permission
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.uuid.Uuid

/**
 * An `HttpURLConnection` that records its request in Lantern, or answers it from a host's
 * mock rule, and forwards everything else to the connection the app opened ([delegate]).
 *
 * **When things happen.** Like the platform's connection, it commits to its request the first
 * time the app connects, writes a body or asks for the response. That is when the request is
 * recorded and the mock rules are consulted, with the method, URL and headers the app set by
 * then. A matched request never reaches [delegate]'s network connection.
 *
 * **When the transaction ends.** With the response body, as on iOS: when the app reads it to
 * the end, when reading fails, or when it closes the stream or disconnects. Disconnecting
 * before the response, or in the middle of reading the body, is how an `HttpURLConnection`
 * is cancelled, and is recorded as `cancelled`; disconnecting after only looking at the
 * status and headers completes the transaction without a body.
 *
 * **Redirects** are followed inside the platform's connection, out of sight. The transaction
 * keeps the URL the app asked for and names the final one in a header (Swift SDK's
 * convention); OkHttp, which shows its hops, records each one separately.
 *
 * **Threads.** An `HttpURLConnection` is used from one thread, except that [disconnect] may
 * come from another to cancel it; the state [disconnect] reads is volatile or atomic.
 */
internal class RecordedHttpURLConnection(
    private val delegate: HttpURLConnection,
    private val capture: NetworkCapture,
) : HttpURLConnection(delegate.url) {
    private val recorder: NetworkRecorder get() = capture.recorder

    /** How this request is answered: decided once, when the app commits to it. */
    private sealed interface Route {
        /** Lantern isn't running: everything goes to [delegate], nothing is recorded. */
        data object PassThrough : Route

        data class Network(val id: Uuid) : Route

        data class Mock(val id: Uuid, val rule: MockRule) : Route {
            val head = MockResponseHead(rule)
        }
    }

    @Volatile
    private var route: Route? = null

    @Volatile
    private var hasResponse = false

    @Volatile
    private var isDisconnected = false
    private val hasEnded = AtomicBoolean(false)

    private var requestBody: BodyCapture? = null

    /** Read when committing: the platform's connection hides request headers once connected. */
    private var requestContentType: String? = null
    private var requestStream: OutputStream? = null
    private var responseStream: InputStream? = null
    private var errorStreamWrapper: InputStream? = null

    /** A response body the app has started to read and not finished: what a disconnect records. */
    private class BodyInProgress(val capture: BodyCapture, val contentType: String?, val expectedSize: Long)

    @Volatile
    private var bodyInProgress: BodyInProgress? = null

    // Committing and answering.

    override fun connect() {
        when (val route = commit()) {
            Route.PassThrough -> delegate.connect()
            is Route.Network -> recordingFailures(route.id) { delegate.connect() }
            is Route.Mock -> connected = true
        }
    }

    override fun getOutputStream(): OutputStream {
        requestStream?.let { return it }
        val target = when (val route = commit()) {
            Route.PassThrough -> return delegate.outputStream
            is Route.Network -> recordingFailures(route.id) { delegate.outputStream }
            is Route.Mock -> {
                // getDoOutput(), not doOutput: in a subclass that name is URLConnection's own field.
                if (!getDoOutput()) throw ProtocolException("cannot write to a URLConnection if doOutput=false - call setDoOutput(true)")
                CapturingOutputStream.Discarding
            }
        }
        val body = BodyCapture(recorder.maximumBodySize).also { requestBody = it }
        return CapturingOutputStream(target, body).also { requestStream = it }
    }

    override fun getResponseCode(): Int = when (val route = respond()) {
        is Route.Mock -> route.head.statusCode
        else -> delegate.responseCode
    }

    override fun getResponseMessage(): String? = when (respond()) {
        is Route.Mock -> ""
        else -> delegate.responseMessage
    }

    override fun getInputStream(): InputStream {
        responseStream?.let { return it }
        val stream = when (val route = respond()) {
            Route.PassThrough -> delegate.inputStream
            // As the platform does for an error status: the body is in the error stream.
            is Route.Mock -> if (route.rule.statusCode >= HTTP_BAD_REQUEST) throw FileNotFoundException(getURL().toString()) else route.bodyStream()
            // Not a failure of the request when it throws: a 4xx body is read from the error stream next.
            is Route.Network -> recordingBody(route.id, delegate.inputStream)
        }
        return stream.also { responseStream = it }
    }

    override fun getErrorStream(): InputStream? {
        errorStreamWrapper?.let { return it }
        if (!hasResponse) return delegate.errorStream
        val stream = when (val route = route) {
            null, Route.PassThrough -> delegate.errorStream
            is Route.Mock -> route.bodyStream().takeIf { route.rule.statusCode >= HTTP_BAD_REQUEST && route.rule.body.size > 0 }
            is Route.Network -> delegate.errorStream?.let { recordingBody(route.id, it) }
        }
        return stream.also { errorStreamWrapper = it }
    }

    override fun disconnect() {
        isDisconnected = true
        delegate.disconnect()
        val id = when (val route = route) {
            is Route.Network -> route.id
            is Route.Mock -> route.id
            null, Route.PassThrough -> return
        }
        val body = bodyInProgress
        when {
            !hasResponse -> endWithFailure(id, NetworkRecorder.CANCELLED)
            body != null -> endTransaction {
                recorder.finishReading(id, body.capture, body.contentType, body.expectedSize, BodyEnd.ClosedEarly, wasCancelled = true)
            }
            else -> endTransaction { recorder.finish(id, body = null) }
        }
    }

    // Response headers. These can't throw, so a failed request answers them with nothing.

    override fun getHeaderField(name: String?): String? = when (val route = respondQuietly()) {
        null -> null
        is Route.Mock -> route.head.value(name)
        else -> delegate.getHeaderField(name)
    }

    override fun getHeaderField(index: Int): String? = when (val route = respondQuietly()) {
        null -> null
        is Route.Mock -> route.head.value(index)
        else -> delegate.getHeaderField(index)
    }

    override fun getHeaderFieldKey(index: Int): String? = when (val route = respondQuietly()) {
        null -> null
        is Route.Mock -> route.head.key(index)
        else -> delegate.getHeaderFieldKey(index)
    }

    override fun getHeaderFields(): Map<String?, List<String>> = when (val route = respondQuietly()) {
        null -> emptyMap()
        is Route.Mock -> route.head.asMap()
        else -> delegate.headerFields
    }

    // The request: settings the app makes before committing, kept by the delegate.

    override fun getURL(): URL = delegate.url

    override fun getRequestMethod(): String = delegate.requestMethod

    override fun setRequestMethod(method: String) {
        delegate.requestMethod = method
    }

    override fun setRequestProperty(key: String, value: String?) = delegate.setRequestProperty(key, value)

    override fun addRequestProperty(key: String, value: String?) = delegate.addRequestProperty(key, value)

    override fun getRequestProperty(key: String?): String? = delegate.getRequestProperty(key)

    override fun getRequestProperties(): Map<String, List<String>> = delegate.requestProperties

    override fun getDoOutput(): Boolean = delegate.doOutput

    override fun setDoOutput(doOutput: Boolean) {
        delegate.doOutput = doOutput
    }

    override fun getDoInput(): Boolean = delegate.doInput

    override fun setDoInput(doInput: Boolean) {
        delegate.doInput = doInput
    }

    override fun getUseCaches(): Boolean = delegate.useCaches

    override fun setUseCaches(useCaches: Boolean) {
        delegate.useCaches = useCaches
    }

    override fun getDefaultUseCaches(): Boolean = delegate.defaultUseCaches

    override fun setDefaultUseCaches(defaultUseCaches: Boolean) {
        delegate.defaultUseCaches = defaultUseCaches
    }

    override fun getAllowUserInteraction(): Boolean = delegate.allowUserInteraction

    override fun setAllowUserInteraction(allowUserInteraction: Boolean) {
        delegate.allowUserInteraction = allowUserInteraction
    }

    override fun getIfModifiedSince(): Long = delegate.ifModifiedSince

    override fun setIfModifiedSince(ifModifiedSince: Long) {
        delegate.ifModifiedSince = ifModifiedSince
    }

    override fun getConnectTimeout(): Int = delegate.connectTimeout

    override fun setConnectTimeout(timeout: Int) {
        delegate.connectTimeout = timeout
    }

    override fun getReadTimeout(): Int = delegate.readTimeout

    override fun setReadTimeout(timeout: Int) {
        delegate.readTimeout = timeout
    }

    override fun getInstanceFollowRedirects(): Boolean = delegate.instanceFollowRedirects

    override fun setInstanceFollowRedirects(followRedirects: Boolean) {
        delegate.instanceFollowRedirects = followRedirects
    }

    override fun setChunkedStreamingMode(chunkLength: Int) = delegate.setChunkedStreamingMode(chunkLength)

    override fun setFixedLengthStreamingMode(contentLength: Int) = delegate.setFixedLengthStreamingMode(contentLength)

    override fun setFixedLengthStreamingMode(contentLength: Long) = delegate.setFixedLengthStreamingMode(contentLength)

    override fun usingProxy(): Boolean = delegate.usingProxy()

    override fun getPermission(): Permission? = delegate.permission

    override fun toString(): String = "Lantern($delegate)"

    // Recording.

    private fun commit(): Route = route ?: decideRoute().also { route = it }

    private fun decideRoute(): Route {
        if (!capture.isRecording) return Route.PassThrough
        val method = delegate.requestMethod
        val url = delegate.url.toString()
        val rule = capture.mocks.match(method, url)
        // Read now: the platform's connection refuses to show them once it is connected.
        val headers = delegate.requestProperties.flatMap { (name, values) -> values.map { name to it } }
        requestContentType = delegate.getRequestProperty("Content-Type")
        val id = recorder.begin(method, url, headers, rule?.id)
        return if (rule != null) Route.Mock(id, rule) else Route.Network(id)
    }

    /** Commits, and gets the response the first time it is asked for, recording it. */
    private fun respond(): Route {
        val route = commit()
        if (hasResponse) return route
        when (route) {
            Route.PassThrough -> Unit
            is Route.Network -> recordingFailures(route.id) { receiveFromNetwork(route.id) }
            is Route.Mock -> recordingFailures(route.id) { receiveMock(route) }
        }
        hasResponse = true
        return route
    }

    /** [respond] for the accessors that can't throw: `null` when the request failed. */
    private fun respondQuietly(): Route? = try {
        respond()
    } catch (_: IOException) {
        null
    }

    private fun receiveFromNetwork(id: Uuid) {
        val statusCode = delegate.responseCode
        recordRequestBody(id)
        val headers = delegate.headerFields.flatMap { (name, values) -> if (name == null) emptyList() else values.map { name to it } }
        recorder.receive(id, statusCode, headers, finalUrl = delegate.url.toString())
        if (!mayHaveBody(statusCode) || delegate.contentLengthLong == 0L) endTransaction { recorder.finish(id, body = null) }
    }

    /** Plays a rule back: the delay first (a disconnect ends it), then the whole response at once. */
    private fun receiveMock(route: Route.Mock) {
        MockDelay.await(route.rule.delay) { isDisconnected }
        recordRequestBody(route.id)
        recorder.receive(route.id, route.rule.statusCode, route.head.fields)
        val body = BodyCapture.of(route.rule.body.toByteArray(), recorder.maximumBodySize)
        endTransaction { recorder.finish(route.id, body.toHttpBody(route.head.value("Content-Type"))) }
    }

    private fun recordingBody(id: Uuid, stream: InputStream): InputStream {
        val body = BodyInProgress(BodyCapture(recorder.maximumBodySize), delegate.contentType, delegate.contentLengthLong)
        bodyInProgress = body
        return CapturingInputStream(stream, body.capture) { end ->
            bodyInProgress = null
            endTransaction { recorder.finishReading(id, body.capture, body.contentType, body.expectedSize, end, isDisconnected) }
        }
    }

    private fun recordRequestBody(id: Uuid) {
        recorder.recordRequestBody(id, requestBody?.toHttpBody(requestContentType))
    }

    private inline fun <T> recordingFailures(id: Uuid, work: () -> T): T = try {
        work()
    } catch (error: IOException) {
        endWithFailure(id, describeFailure(error, isDisconnected))
        throw error
    }

    private fun endWithFailure(id: Uuid, description: String) {
        endTransaction {
            recordRequestBody(id)
            recorder.finish(id, body = null, failure = description)
        }
    }

    /** A transaction ends once, whichever of the reading thread and a disconnect gets there first. */
    private inline fun endTransaction(end: () -> Unit) {
        if (hasEnded.compareAndSet(false, true)) end()
    }

    private fun mayHaveBody(statusCode: Int): Boolean =
        delegate.requestMethod != "HEAD" && statusCode !in 100..199 && statusCode != HTTP_NO_CONTENT && statusCode != HTTP_NOT_MODIFIED

    private fun Route.Mock.bodyStream(): InputStream = ByteArrayInputStream(rule.body.toByteArray())
}
