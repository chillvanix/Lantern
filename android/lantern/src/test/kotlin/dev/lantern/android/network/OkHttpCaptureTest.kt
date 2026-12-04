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
import kotlin.test.assertNull
import kotlin.uuid.Uuid
import mockwebserver3.MockResponse
import okhttp3.OkHttpClient
import okhttp3.Request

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
}
