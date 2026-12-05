//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network.urlconnection

import dev.lantern.android.network.BodyCapture
import dev.lantern.android.network.MockDelay
import dev.lantern.android.network.NetworkCapture
import dev.lantern.android.network.describeFailure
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
 * status and headers completes the transaction without a body. An app that does none of
 * these and drops the connection still gets its row ended, once the connection is garbage
 * collected ([ConnectionTransaction] has the details).
 *
 * **Redirects** are followed inside the platform's connection, out of sight. The transaction
 * keeps the URL the app asked for and names the final one in a header (Swift SDK's
 * convention); OkHttp, which shows its hops, records each one separately.
 *
 * **Threads.** An `HttpURLConnection` is used from one thread, except that [disconnect] may
 * come from another to cancel it; the state [disconnect] reads is volatile.
 */
internal class RecordedHttpURLConnection(
    private val delegate: HttpURLConnection,
    private val capture: NetworkCapture,
) : HttpURLConnection(delegate.url) {
    /** How this request is answered: decided once, when the app commits to it. */
    private sealed interface Route {
        /** Lantern isn't running: everything goes to [delegate], nothing is recorded. */
        data object PassThrough : Route

        /** A request Lantern records, whichever way it is answered. */
        sealed interface Recorded : Route {
            val transaction: ConnectionTransaction
        }

        class Network(override val transaction: ConnectionTransaction) : Recorded

        class Mock(override val transaction: ConnectionTransaction, val rule: MockRule) : Recorded {
            val head = MockResponseHead(rule)
        }
    }

    @Volatile
    private var route: Route? = null

    @Volatile
    private var isDisconnected = false

    private var requestStream: OutputStream? = null
    private var responseStream: InputStream? = null
    private var errorStreamWrapper: InputStream? = null

    private val transaction: ConnectionTransaction? get() = (route as? Route.Recorded)?.transaction

    private val hasResponse: Boolean get() = transaction?.hasResponse == true

    // Committing and answering.

    override fun connect() {
        when (val route = commit()) {
            Route.PassThrough -> delegate.connect()
            is Route.Network -> recordingFailures(route.transaction) { delegate.connect() }
            is Route.Mock -> connected = true
        }
    }

    override fun getOutputStream(): OutputStream {
        requestStream?.let { return it }
        val route = commit()
        if (route !is Route.Recorded) return delegate.outputStream
        val target = when (route) {
            is Route.Network -> recordingFailures(route.transaction) { delegate.outputStream }
            is Route.Mock -> {
                // getDoOutput(), not doOutput: in a subclass that name is URLConnection's own field.
                if (!getDoOutput()) throw ProtocolException("cannot write to a URLConnection if doOutput=false - call setDoOutput(true)")
                CapturingOutputStream.Discarding
            }
        }
        return CapturingOutputStream(target, route.transaction.captureRequestBody()).also { requestStream = it }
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
            is Route.Network -> recordingBody(route.transaction, delegate.inputStream)
        }
        return stream.also { responseStream = it }
    }

    override fun getErrorStream(): InputStream? {
        errorStreamWrapper?.let { return it }
        if (!hasResponse) return delegate.errorStream
        val stream = when (val route = route) {
            null, Route.PassThrough -> delegate.errorStream
            is Route.Mock -> route.bodyStream().takeIf { route.rule.statusCode >= HTTP_BAD_REQUEST && route.rule.body.size > 0 }
            is Route.Network -> delegate.errorStream?.let { recordingBody(route.transaction, it) }
        }
        return stream.also { errorStreamWrapper = it }
    }

    override fun disconnect() {
        isDisconnected = true
        delegate.disconnect()
        transaction?.disconnect()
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
        val id = capture.recorder.begin(method, url, headers, rule?.id)
        val transaction = ConnectionTransaction(capture.recorder, id, requestContentType = delegate.getRequestProperty("Content-Type"))
        transaction.watch(connection = this)
        return if (rule != null) Route.Mock(transaction, rule) else Route.Network(transaction)
    }

    /** Commits, and gets the response the first time it is asked for, recording it. */
    private fun respond(): Route {
        val route = commit()
        if (route !is Route.Recorded || route.transaction.hasResponse) return route
        recordingFailures(route.transaction) {
            when (route) {
                is Route.Network -> receiveFromNetwork(route.transaction)
                is Route.Mock -> receiveMock(route)
            }
        }
        return route
    }

    /** [respond] for the accessors that can't throw: `null` when the request failed. */
    private fun respondQuietly(): Route? = try {
        respond()
    } catch (_: IOException) {
        null
    }

    private fun receiveFromNetwork(transaction: ConnectionTransaction) {
        val statusCode = delegate.responseCode
        val headers = delegate.headerFields.flatMap { (name, values) -> if (name == null) emptyList() else values.map { name to it } }
        transaction.receive(statusCode, headers, finalUrl = delegate.url.toString())
        if (!mayHaveBody(statusCode) || delegate.contentLengthLong == 0L) transaction.complete()
    }

    /** Plays a rule back: the delay first (a disconnect ends it), then the whole response at once. */
    private fun receiveMock(route: Route.Mock) {
        MockDelay.await(route.rule.delay) { isDisconnected }
        route.transaction.receive(route.rule.statusCode, route.head.fields)
        val body = BodyCapture.of(route.rule.body.toByteArray(), capture.recorder.maximumBodySize)
        route.transaction.complete(body.toHttpBody(route.head.value("Content-Type")))
    }

    /**
     * The response body stream, recording as the app reads it. Its end callback refers to this
     * connection on purpose: an app that keeps reading the stream after dropping the
     * connection keeps the connection reachable, so its transaction isn't taken as abandoned.
     */
    private fun recordingBody(transaction: ConnectionTransaction, stream: InputStream): InputStream {
        val body = transaction.captureResponseBody(delegate.contentType, delegate.contentLengthLong)
        return CapturingInputStream(stream, body) { end ->
            transaction.finishBody(end, wasCancelled = this@RecordedHttpURLConnection.isDisconnected)
        }
    }

    /**
     * Runs [work], ending [transaction] as failed if it throws. Any exception, not only an
     * IOException: a `SecurityException` from a missing permission fails the request too.
     */
    private inline fun <T> recordingFailures(transaction: ConnectionTransaction, work: () -> T): T = try {
        work()
    } catch (error: Exception) {
        transaction.fail(describeFailure(error, isDisconnected))
        throw error
    }

    private fun mayHaveBody(statusCode: Int): Boolean =
        delegate.requestMethod != "HEAD" && statusCode !in 100..199 && statusCode != HTTP_NO_CONTENT && statusCode != HTTP_NOT_MODIFIED

    private fun Route.Mock.bodyStream(): InputStream = ByteArrayInputStream(rule.body.toByteArray())
}
