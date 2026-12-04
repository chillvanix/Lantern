//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import dev.lantern.protocol.HttpHeader
import dev.lantern.protocol.HttpTransaction
import dev.lantern.protocol.MockRule
import java.net.ServerSocket
import java.util.concurrent.TimeUnit
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFails
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.TimeSource
import kotlin.uuid.Uuid
import kotlinx.io.bytestring.ByteString
import kotlinx.io.bytestring.decodeToString
import mockwebserver3.MockResponse
import mockwebserver3.MockWebServer

/**
 * What every HTTP stack Lantern hooks into must do the same way, against a real local
 * server: record requests as the Swift SDK does, and answer them from mock rules without
 * touching the network. The mock cases are the Swift SDK's `ResponseMockTests`, ported.
 *
 * Each stack runs this whole suite through a subclass; what only one stack does (OkHttp's
 * redirect hops, say) is tested in that subclass.
 */
abstract class HttpStackContract {
    @Volatile
    private var isRunning = true

    internal val capture = testCapture(maximumBodySize = BODY_LIMIT, isRunning = { isRunning })
    internal val recorder: NetworkRecorder get() = capture.recorder
    internal abstract val stack: HttpStack
    protected val server = MockWebServer().apply { start() }

    protected fun url(path: String): String = server.url(path).toString()

    @AfterTest
    fun stopTheServer() {
        stack.close()
        server.close()
    }

    // Recording.

    @Test
    fun recordsARequestWithItsHeadersStatusAndBodies() {
        server.enqueue(
            MockResponse.Builder().code(201).setHeader("Content-Type", "application/json").setHeader("X-Trace", "abc")
                .body("""{"id":7}""").build(),
        )
        val order = """{"drink":"Flat White"}"""

        val response = stack.send(
            TestRequest(url("/orders"), "POST", listOf("Accept" to "application/json"), order.encodeToByteArray(), "application/json"),
        )

        assertEquals(201, response.code)
        assertEquals(order, server.takeRequest().body?.utf8())
        val transaction = recorder.awaitEnded(url("/orders"))
        assertEquals("POST", transaction.method)
        assertEquals(HttpTransaction.State.Completed, transaction.state)
        assertEquals(201, transaction.statusCode)
        assertTrue("application/json" in transaction.requestHeaders.values("Accept"))
        assertEquals(order, transaction.requestBody?.data?.decodeToString())
        assertEquals(listOf("abc"), transaction.responseHeaders.values("X-Trace"))
        assertEquals("""{"id":7}""", transaction.responseBody?.data?.decodeToString())
        assertEquals("application/json", transaction.responseBody?.contentType)
        assertNull(transaction.mockRuleId)
        assertTrue(assertNotNull(transaction.duration) >= 0)
    }

    @Test
    fun redactsSecretHeadersBothWays() {
        server.enqueue(MockResponse.Builder().setHeader("Set-Cookie", "session=1").body("ok").build())

        stack.send(TestRequest(url("/me"), headers = listOf("X-API-Key" to "secret")))

        val transaction = recorder.awaitEnded(url("/me"))
        assertEquals(listOf(HttpHeader.REDACTED_VALUE), transaction.requestHeaders.values("X-API-Key"))
        assertEquals(listOf(HttpHeader.REDACTED_VALUE), transaction.responseHeaders.values("Set-Cookie"))
    }

    @Test
    fun keepsOnlyAPrefixOfALargeResponse() {
        val payload = ByteArray(3 * 1024 * 1024) { 'A'.code.toByte() }
        server.enqueue(MockResponse.Builder().body(okio.Buffer().write(payload)).build())

        val response = stack.send(TestRequest(url("/big")))

        assertEquals(payload.size, response.body.size, "the app still gets everything")
        val body = assertNotNull(recorder.awaitEnded(url("/big")).responseBody)
        assertEquals(BODY_LIMIT, body.data.size)
        assertEquals(payload.size.toLong(), body.totalSize)
        assertTrue(body.isTruncated)
    }

    /** Where iOS spools a large upload to disk, Android streams it: the server gets it all, Lantern a prefix. */
    @Test
    fun keepsOnlyAPrefixOfALargeUpload() {
        val upload = ByteArray(12 * 1024 * 1024) { (it % 251).toByte() }
        server.enqueue(MockResponse.Builder().body("stored").build())

        stack.send(TestRequest(url("/upload"), "PUT", body = upload))

        assertEquals(upload.size.toLong(), server.takeRequest().bodySize)
        val body = assertNotNull(recorder.awaitEnded(url("/upload")).requestBody)
        assertContentEquals(upload.copyOf(BODY_LIMIT), body.data.toByteArray())
        assertEquals(upload.size.toLong(), body.totalSize)
    }

    @Test
    fun recordsARequestThatFails() {
        val closedPort = ServerSocket(0).use { it.localPort }
        val target = "http://127.0.0.1:$closedPort/unreachable"

        assertFails { stack.send(TestRequest(target)) }

        val transaction = recorder.awaitEnded(target)
        assertEquals(HttpTransaction.State.Failed, transaction.state)
        assertNull(transaction.statusCode)
        assertTrue(!transaction.errorDescription.isNullOrBlank())
    }

    @Test
    fun aRequestTheAppCancelsIsRecordedAsCancelled() {
        server.enqueue(MockResponse.Builder().headersDelay(10, TimeUnit.SECONDS).body("late").build())
        val request = stack.start(TestRequest(url("/slow")))
        awaitValue(what = "the request to reach the server") { server.requestCount.takeIf { it > 0 } }

        request.cancel()

        assertFails { request.await() }
        val transaction = recorder.awaitEnded(url("/slow"))
        assertEquals(HttpTransaction.State.Failed, transaction.state)
        assertEquals(NetworkRecorder.CANCELLED, transaction.errorDescription)
    }

    @Test
    fun recordsNothingWhileLanternIsOff() {
        isRunning = false
        capture.mocks.replace(listOf(MockRule(Uuid.random(), urlPattern = "*", body = ByteString("mock".encodeToByteArray()))))
        server.enqueue(MockResponse.Builder().body("real").build())

        val response = stack.send(TestRequest(url("/off")))

        assertEquals("real", response.body.decodeToString())
        assertTrue(recorder.transactions.history().isEmpty())
    }

    // Mocks: the Swift SDK's ResponseMockTests.

    @Test
    fun aMatchingRuleAnswersInsteadOfTheNetwork() {
        val rule = MockRule(
            id = Uuid.random(),
            method = "GET",
            urlPattern = url("/todos/*"),
            statusCode = 418,
            headers = listOf(HttpHeader("Content-Type", "application/json"), HttpHeader("X-Mocked", "yes")),
            body = ByteString("""{"title":"mocked"}""".encodeToByteArray()),
        )
        capture.mocks.replace(listOf(rule))

        val response = stack.send(TestRequest(url("/todos/1")))

        assertEquals(418, response.code)
        assertEquals("yes", response.header("X-Mocked"))
        assertEquals("""{"title":"mocked"}""", response.body.decodeToString())
        assertEquals(0, server.requestCount, "a mocked request never reaches the network")
        val transaction = recorder.awaitEnded(url("/todos/1"))
        assertEquals(rule.id, transaction.mockRuleId)
        assertEquals(418, transaction.statusCode)
        assertEquals(HttpTransaction.State.Completed, transaction.state)
        assertEquals("application/json", transaction.responseBody?.contentType)
        assertEquals(listOf("18"), transaction.responseHeaders.values("Content-Length"))
    }

    @Test
    fun requestsNoRuleMatchesGoToTheNetwork() {
        capture.mocks.replace(
            listOf(
                MockRule(Uuid.random(), method = "POST", urlPattern = url("/a"), body = ByteString("wrong method".encodeToByteArray())),
                MockRule(Uuid.random(), isEnabled = false, urlPattern = url("/a"), body = ByteString("disabled".encodeToByteArray())),
                MockRule(Uuid.random(), urlPattern = url("/other"), body = ByteString("other path".encodeToByteArray())),
            ),
        )
        server.enqueue(MockResponse.Builder().body("real").build())

        val response = stack.send(TestRequest(url("/a")))

        assertEquals("real", response.body.decodeToString())
        assertEquals(1, server.requestCount)
        assertNull(recorder.awaitEnded(url("/a")).mockRuleId)
    }

    @Test
    fun theFirstMatchingRuleWins() {
        capture.mocks.replace(
            listOf(
                MockRule(Uuid.random(), urlPattern = url("/users/42"), body = ByteString("specific".encodeToByteArray())),
                MockRule(Uuid.random(), urlPattern = url("/*"), body = ByteString("catch-all".encodeToByteArray())),
            ),
        )

        val specific = stack.send(TestRequest(url("/users/42?expand=1")))
        val general = stack.send(TestRequest(url("/users/7")))

        assertEquals("specific", specific.body.decodeToString())
        assertEquals("catch-all", general.body.decodeToString())
        assertEquals(0, server.requestCount)
    }

    @Test
    fun aDelayedMockArrivesLate() {
        capture.mocks.replace(listOf(MockRule(Uuid.random(), urlPattern = url("/slow"), body = ByteString("ok".encodeToByteArray()), delay = 0.4)))
        val start = TimeSource.Monotonic.markNow()

        val response = stack.send(TestRequest(url("/slow")))

        assertTrue(start.elapsedNow() >= 380.milliseconds)
        assertEquals("ok", response.body.decodeToString())
        assertTrue(assertNotNull(recorder.awaitEnded(url("/slow")).duration) >= 0.38)
    }

    @Test
    fun cancellingDuringTheDelayEndsTheRowAsCancelled() {
        capture.mocks.replace(listOf(MockRule(Uuid.random(), urlPattern = url("/never"), body = ByteString("late".encodeToByteArray()), delay = 5.0)))
        val request = stack.start(TestRequest(url("/never")))
        awaitValue(what = "the mocked request to start") { recorder.transactionsFor(url("/never")).firstOrNull() }
        val cancelledAt = TimeSource.Monotonic.markNow()

        request.cancel()

        assertFails { request.await() }
        val transaction = recorder.awaitEnded(url("/never"))
        assertTrue(cancelledAt.elapsedNow() < 2_000.milliseconds, "the delay ends with the cancellation")
        assertEquals(HttpTransaction.State.Failed, transaction.state)
        assertEquals(NetworkRecorder.CANCELLED, transaction.errorDescription)
        assertEquals(0, server.requestCount)
    }

    @Test
    fun aMockedRequestStillShowsItsBody() {
        capture.mocks.replace(listOf(MockRule(Uuid.random(), method = "POST", urlPattern = url("/orders"), statusCode = 201)))

        val response = stack.send(TestRequest(url("/orders"), "POST", body = "espresso".encodeToByteArray(), contentType = "text/plain"))

        assertEquals(201, response.code)
        val transaction = recorder.awaitEnded(url("/orders"))
        assertEquals("espresso", transaction.requestBody?.data?.decodeToString())
        assertEquals("text/plain", transaction.requestBody?.contentType?.substringBefore(';'))
        assertEquals(0, server.requestCount)
    }

    protected companion object {
        const val BODY_LIMIT = 1024
    }
}
