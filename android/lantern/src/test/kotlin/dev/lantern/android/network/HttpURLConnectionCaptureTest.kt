//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import dev.lantern.android.network.urlconnection.RecordedHttpURLConnection
import dev.lantern.protocol.HttpTransaction
import java.net.HttpURLConnection
import java.net.URI
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import mockwebserver3.MockResponse

/**
 * `HttpURLConnection` as the JVM implements it; the instrumented tests run the same wrapper
 * against Android's own implementation.
 */
class HttpURLConnectionCaptureTest : HttpStackContract() {
    override val stack: UrlConnectionStack = UrlConnectionStack(capture)

    /** The platform follows redirects out of sight: one transaction, naming where it ended up. */
    @Test
    fun aFollowedRedirectIsOneTransactionThatNamesTheFinalUrl() {
        server.enqueue(MockResponse.Builder().code(302).setHeader("Location", "/b").build())
        server.enqueue(MockResponse.Builder().body("b").build())

        val response = stack.send(TestRequest(url("/a")))

        assertEquals("b", response.body.decodeToString())
        val transaction = recorder.awaitEnded(url("/a"))
        assertEquals(200, transaction.statusCode)
        assertEquals(listOf(url("/b")), transaction.responseHeaders.values(NetworkRecorder.FINAL_URL_HEADER))
    }

    @Test
    fun disconnectingAfterTheHeadersCompletesWithoutABody() {
        server.enqueue(MockResponse.Builder().body("unread").build())
        val connection = open(url("/headers-only"))

        assertEquals(200, connection.responseCode)
        connection.disconnect()

        val transaction = recorder.awaitEnded(url("/headers-only"))
        assertEquals(HttpTransaction.State.Completed, transaction.state)
        assertNull(transaction.errorDescription)
    }

    @Test
    fun anErrorStatusIsReadFromTheErrorStream() {
        server.enqueue(MockResponse.Builder().code(404).body("no such drink").build())

        val response = stack.send(TestRequest(url("/missing")))

        assertEquals(404, response.code)
        val transaction = recorder.awaitEnded(url("/missing"))
        assertEquals(HttpTransaction.State.Completed, transaction.state)
        assertEquals("no such drink", transaction.responseBody?.data?.toByteArray()?.decodeToString())
    }

    private fun open(url: String): HttpURLConnection = RecordedHttpURLConnection(URI(url).toURL().openConnection() as HttpURLConnection, capture)
}
