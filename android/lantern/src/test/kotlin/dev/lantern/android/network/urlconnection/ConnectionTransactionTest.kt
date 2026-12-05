//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network.urlconnection

import dev.lantern.android.network.BodyEnd
import dev.lantern.android.network.NetworkRecorder
import dev.lantern.android.network.awaitValue
import dev.lantern.protocol.HttpTransaction
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.time.Clock
import kotlin.time.Duration.Companion.hours
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Instant
import kotlinx.io.bytestring.decodeToString

/**
 * How an `HttpURLConnection`'s transaction ends, above all when the app lets go of the
 * connection without ending it. The "connection" here is a plain object the test drops; the
 * garbage collector's notice is awaited by asking for collections until it comes.
 */
class ConnectionTransactionTest {
    private val clock = object : Clock {
        @Volatile
        var now = Instant.fromEpochMilliseconds(1_700_000_000_000)

        override fun now(): Instant = now
    }
    private val recorder = NetworkRecorder(maximumBodySize = 4, clock = clock)

    @Test
    fun aResponseNobodyReadsEndsWhenItArrivedOnceTheConnectionIsGone() {
        val transaction = watchedTransaction()
        clock.now += 40.milliseconds
        transaction.receive(500, listOf("Content-Type" to "text/plain"))
        clock.now += 1.hours

        val row = awaitAbandoned(transaction)

        assertEquals(HttpTransaction.State.Completed, row.state)
        assertEquals(500, row.statusCode)
        assertNull(row.errorDescription)
        assertEquals(0.04, row.duration, "the hour before the collector ran isn't the request's")
    }

    @Test
    fun aBodyLeftHalfReadCompletesWithTheSizeTheResponseAnnounced() {
        val transaction = watchedTransaction()
        transaction.receive(200, emptyList())
        transaction.captureResponseBody("text/plain", expectedSize = 10).append("menu".encodeToByteArray())

        val row = awaitAbandoned(transaction)

        assertEquals(HttpTransaction.State.Completed, row.state)
        assertEquals("menu", row.responseBody?.data?.decodeToString())
        assertEquals(10L, row.responseBody?.totalSize)
    }

    @Test
    fun aRequestDroppedBeforeItsResponseIsCancelled() {
        val transaction = watchedTransaction()
        transaction.captureRequestBody().append("order".encodeToByteArray())

        val row = awaitAbandoned(transaction)

        assertEquals(HttpTransaction.State.Failed, row.state)
        assertEquals(NetworkRecorder.CANCELLED, row.errorDescription)
        assertEquals("orde", row.requestBody?.data?.decodeToString(), "what the app had written, as far as Lantern keeps it")
    }

    @Test
    fun aDisconnectDuringTheBodyCancels() {
        val transaction = ConnectionTransaction(recorder, recorder.begin("GET", URL, emptyList()), requestContentType = null)
        transaction.receive(200, emptyList())
        transaction.captureResponseBody("text/plain", expectedSize = 10).append("me".encodeToByteArray())

        transaction.disconnect()

        val row = row(transaction)
        assertEquals(HttpTransaction.State.Failed, row.state)
        assertEquals(NetworkRecorder.CANCELLED, row.errorDescription)
    }

    @Test
    fun theFirstEndWins() {
        val transaction = ConnectionTransaction(recorder, recorder.begin("GET", URL, emptyList()), requestContentType = null)
        transaction.receive(200, emptyList())
        transaction.captureResponseBody("text/plain", expectedSize = -1).append("menu".encodeToByteArray())
        transaction.finishBody(BodyEnd.Exhausted, wasCancelled = false)

        transaction.disconnect()

        val row = row(transaction)
        assertEquals(HttpTransaction.State.Completed, row.state)
        assertEquals("menu", row.responseBody?.data?.decodeToString())
    }

    /** A transaction watching a connection that nothing refers to once this returns. */
    private fun watchedTransaction(): ConnectionTransaction {
        val transaction = ConnectionTransaction(recorder, recorder.begin("POST", URL, emptyList()), requestContentType = "text/plain")
        transaction.watch(connection = Any())
        return transaction
    }

    private fun awaitAbandoned(transaction: ConnectionTransaction): HttpTransaction =
        awaitValue(what = "the dropped connection's transaction to end") {
            System.gc()
            row(transaction).takeIf { it.state != HttpTransaction.State.Pending }
        }

    private fun row(transaction: ConnectionTransaction): HttpTransaction =
        recorder.transactions.history().single { it.id == transaction.id }

    private companion object {
        const val URL = "https://api.test/orders"
    }
}
