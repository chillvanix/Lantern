//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import dev.lantern.protocol.HttpHeader
import dev.lantern.protocol.HttpTransaction
import java.io.Closeable
import java.util.concurrent.CompletableFuture
import java.util.concurrent.ExecutionException
import java.util.concurrent.TimeUnit
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlin.time.TimeSource

/** A request as the tests describe it, whichever HTTP stack sends it. */
internal data class TestRequest(
    val url: String,
    val method: String = "GET",
    val headers: List<Pair<String, String>> = emptyList(),
    val body: ByteArray? = null,
    val contentType: String = "application/octet-stream",
)

/** A response as the app got it. Header names are lower-cased; the last value of a name wins. */
internal class TestResponse(val code: Int, val headers: Map<String, String>, val body: ByteArray) {
    fun header(name: String): String? = headers[name.lowercase()]
}

/** A request on its way, on a thread of its own, that the test may cancel the way the app would. */
internal class InFlight(private val response: CompletableFuture<TestResponse>, private val cancelling: () -> Unit) {
    fun cancel() = cancelling()

    /** The response, or the exception the HTTP stack threw at the app. */
    fun await(): TestResponse = try {
        response.get(TIMEOUT_SECONDS, TimeUnit.SECONDS)
    } catch (failure: ExecutionException) {
        throw failure.cause ?: failure
    }

    private companion object {
        const val TIMEOUT_SECONDS = 20L
    }
}

/** One of the HTTP stacks Lantern records — OkHttp, HttpURLConnection, Ktor — driven the way an app drives it. */
internal interface HttpStack : Closeable {
    fun start(request: TestRequest): InFlight

    fun send(request: TestRequest): TestResponse = start(request).await()

    override fun close() = Unit
}

/** A capture that records while [isRunning] says so, with a small body limit that tests can exceed cheaply. */
internal fun testCapture(maximumBodySize: Int = 1024, isRunning: () -> Boolean = { true }): NetworkCapture =
    NetworkCapture(NetworkRecorder(maximumBodySize = maximumBodySize), ResponseMocks(), isRunning)

internal fun NetworkRecorder.transactionsFor(url: String): List<HttpTransaction> = transactions.history().filter { it.url == url }

/**
 * The transaction for [url] once it has ended. The HTTP stacks end some transactions on
 * threads of their own (a cancelled call, a body Ktor reads ahead), so this polls.
 */
internal fun NetworkRecorder.awaitEnded(url: String, timeout: Duration = 5.seconds): HttpTransaction =
    awaitValue(timeout, "the transaction for $url to end") {
        transactionsFor(url).lastOrNull()?.takeIf { it.state != HttpTransaction.State.Pending }
    }

internal fun <T : Any> awaitValue(timeout: Duration = 5.seconds, what: String, value: () -> T?): T {
    val start = TimeSource.Monotonic.markNow()
    while (start.elapsedNow() < timeout) {
        value()?.let { return it }
        Thread.sleep(POLL_INTERVAL_MILLIS)
    }
    return value() ?: throw AssertionError("Timed out waiting for $what")
}

/** The values of a header, in order, whatever the case of its name. */
internal fun List<HttpHeader>.values(name: String): List<String> = filter { it.name.equals(name, ignoreCase = true) }.map { it.value }

private const val POLL_INTERVAL_MILLIS = 10L
