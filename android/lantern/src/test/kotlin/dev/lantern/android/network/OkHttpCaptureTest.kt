//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import dev.lantern.android.addLantern
import dev.lantern.android.network.okhttp.LanternInterceptor
import dev.lantern.protocol.HttpHeader
import dev.lantern.protocol.HttpTransaction
import dev.lantern.protocol.MockRule
import java.util.concurrent.TimeUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.uuid.Uuid
import kotlinx.io.bytestring.decodeToString
import mockwebserver3.MockResponse
import okhttp3.MediaType
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody
import okio.BufferedSink

/** OkHttp, and what only OkHttp shows: the hops of a redirect it follows. */
class OkHttpCaptureTest : HttpStackContract() {
    override val stack: OkHttpStack = OkHttpStack(capture)

    @Test
    fun eachHopOfAFollowedRedirectIsATransactionOfItsOwn() {
        server.enqueue(MockResponse.Builder().code(302).setHeader("Location", "/b").body("Found. Redirecting to /b").build())
        server.enqueue(MockResponse.Builder().body("b").build())

        val response = stack.send(TestRequest(url("/a")))

        assertEquals("b", response.body.decodeToString())
        val hop = recorder.awaitEnded(url("/a"))
        assertEquals(302, hop.statusCode)
        assertEquals(HttpTransaction.State.Completed, hop.state)
        assertNull(hop.errorDescription)
        assertEquals(url("/b"), hop.redirectedTo)
        val next = recorder.awaitEnded(url("/b"))
        assertEquals(200, next.statusCode)
        assertNull(next.redirectedTo)
        assertEquals("b", next.responseBody?.data?.toByteArray()?.decodeToString())
    }

    /** POST, redirect, GET: OkHttp drops the body on the way to `/b`, and so must the row for `/b`. */
    @Test
    fun aRedirectThatTurnsAPostIntoAGetRecordsTheBodyOnlyWhereItWasSent() {
        server.enqueue(MockResponse.Builder().code(302).setHeader("Location", "/b").build())
        server.enqueue(MockResponse.Builder().body("b").build())

        stack.send(TestRequest(url("/a"), "POST", body = "hello".encodeToByteArray(), contentType = "text/plain"))

        val post = recorder.awaitEnded(url("/a"))
        assertEquals("POST", post.method)
        assertEquals("hello", post.requestBody?.data?.decodeToString())
        val get = recorder.awaitEnded(url("/b"))
        assertEquals("GET", get.method)
        assertNull(get.requestBody)
        assertEquals("hello", server.takeRequest().body?.utf8())
        assertEquals(0L, server.takeRequest().bodySize, "the GET really went without a body")
    }

    /** A 307 sends the same request again, body and all, and each row shows it. */
    @Test
    fun aRedirectThatKeepsTheMethodRecordsTheBodyOnEveryHop() {
        server.enqueue(MockResponse.Builder().code(307).setHeader("Location", "/b").build())
        server.enqueue(MockResponse.Builder().body("b").build())

        stack.send(TestRequest(url("/a"), "POST", body = "hello".encodeToByteArray(), contentType = "text/plain"))

        assertEquals("hello", recorder.awaitEnded(url("/a")).requestBody?.data?.decodeToString())
        val second = recorder.awaitEnded(url("/b"))
        assertEquals("POST", second.method)
        assertEquals("hello", second.requestBody?.data?.decodeToString())
    }

    /** Anything thrown below Lantern ends the row, not only an IOException. */
    @Test
    fun aRuntimeExceptionBelowLanternFailsTheRow() {
        OkHttpStack(capture) { addNetworkInterceptor { throw IllegalStateException("boom") } }.use { failing ->
            assertFailsWith<IllegalStateException> { failing.send(TestRequest(url("/boom"))) }
        }

        val transaction = recorder.awaitEnded(url("/boom"))
        assertEquals(HttpTransaction.State.Failed, transaction.state)
        assertEquals("boom", transaction.errorDescription)
    }

    /** A large upload that never goes out is read only as far as the prefix Lantern keeps. */
    @Test
    fun anUnsentUploadIsReadOnlyAsFarAsThePrefix() {
        capture.mocks.replace(listOf(MockRule(Uuid.random(), method = "PUT", urlPattern = url("/upload"), statusCode = 201)))
        val upload = CountingRequestBody(size = 10L * 1024 * 1024)

        stack.client.newCall(Request.Builder().url(url("/upload")).put(upload).build()).execute().close()

        val body = assertNotNull(recorder.awaitEnded(url("/upload")).requestBody)
        assertEquals(BODY_LIMIT, body.data.size)
        assertEquals(upload.size, body.totalSize, "the size the body announced")
        assertTrue(upload.bytesWritten < 1024L * 1024, "wrote ${upload.bytesWritten} bytes to capture $BODY_LIMIT")
        assertEquals(0, server.requestCount)
    }

    /** As on iOS: a 3xx is what the rule asked the app to get, so it isn't followed. */
    @Test
    fun aMockedRedirectIsDeliveredAsIs() {
        capture.mocks.replace(
            listOf(MockRule(Uuid.random(), urlPattern = url("/old"), statusCode = 301, headers = listOf(HttpHeader("Location", url("/new"))))),
        )

        val response = stack.send(TestRequest(url("/old")))

        assertEquals(301, response.code)
        assertEquals(0, server.requestCount)
        assertEquals(listOf(url("/old")), recorder.transactions.history().map { it.url })
    }

    @Test
    fun aBodyTheAppClosesEarlyCompletesWithTheSizeTheServerAnnounced() {
        server.enqueue(MockResponse.Builder().body("x".repeat(10_000)).throttleBody(1_000, 50, TimeUnit.MILLISECONDS).build())

        stack.client.newCall(Request.Builder().url(url("/partial")).build()).execute().use { response ->
            response.body.source().readByteArray(100)
        }

        val transaction = recorder.awaitEnded(url("/partial"))
        assertEquals(HttpTransaction.State.Completed, transaction.state)
        assertEquals(10_000L, transaction.responseBody?.totalSize)
    }

    @Test
    fun addLanternAddsTheInterceptorOnce() {
        val builder = OkHttpClient.Builder().addLantern().addLantern()
        val derived = builder.build().newBuilder().addLantern()

        assertEquals(1, builder.interceptors().count { it is LanternInterceptor })
        assertEquals(1, derived.interceptors().count { it is LanternInterceptor })
    }

    /** A body of [size] zero bytes, written in 8 KiB pieces, that counts how much of it was asked for. */
    private class CountingRequestBody(val size: Long) : RequestBody() {
        @Volatile
        var bytesWritten = 0L
            private set

        override fun contentType(): MediaType = "application/octet-stream".toMediaType()

        override fun contentLength(): Long = size

        override fun writeTo(sink: BufferedSink) {
            val piece = ByteArray(8 * 1024)
            while (bytesWritten < size) {
                val count = minOf(piece.size.toLong(), size - bytesWritten).toInt()
                sink.write(piece, 0, count)
                bytesWritten += count
            }
        }
    }
}
