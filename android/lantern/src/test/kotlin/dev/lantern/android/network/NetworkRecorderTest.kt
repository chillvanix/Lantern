//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import dev.lantern.protocol.HttpHeader
import dev.lantern.protocol.HttpTransaction
import dev.lantern.protocol.MockRule
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Clock
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Instant
import kotlin.uuid.Uuid
import kotlinx.io.bytestring.ByteString

/** The recorder's bookkeeping, and the limits it shares with the Swift SDK. */
class NetworkRecorderTest {
    private val clock = object : Clock {
        var now = Instant.fromEpochMilliseconds(1_700_000_000_000)

        override fun now(): Instant = now
    }
    private val recorder = NetworkRecorder(maximumBodySize = 4, clock = clock)

    @Test
    fun aTransactionIsPendingUntilItFinishes() {
        val id = recorder.begin("GET", "https://api.test/menu", listOf("Accept" to "application/json"))
        assertEquals(HttpTransaction.State.Pending, transaction(id).state)

        recorder.receive(id, 200, listOf("Content-Type" to "text/plain"))
        clock.now += 250.milliseconds
        recorder.finish(id, BodyCapture.of("menu".encodeToByteArray(), limit = 4).toHttpBody("text/plain"))

        val finished = transaction(id)
        assertEquals(HttpTransaction.State.Completed, finished.state)
        assertEquals(200, finished.statusCode)
        assertEquals(0.25, finished.duration)
        assertEquals("menu", finished.responseBody?.data?.toByteArray()?.decodeToString())
    }

    @Test
    fun keepsHeadersInTheirOrderWithRepeatsAndRedactsSecrets() {
        val id = recorder.begin("GET", "https://api.test", listOf("Accept" to "a", "cookie" to "id=1", "Accept" to "b"))

        assertEquals(
            listOf(HttpHeader("Accept", "a"), HttpHeader("cookie", HttpHeader.REDACTED_VALUE), HttpHeader("Accept", "b")),
            transaction(id).requestHeaders,
        )
    }

    @Test
    fun aFinalUrlThatDiffersIsKeptAsAHeader() {
        val moved = recorder.begin("GET", "https://api.test/a", emptyList())
        val stayed = recorder.begin("GET", "https://api.test/b", emptyList())

        recorder.receive(moved, 200, emptyList(), finalUrl = "https://api.test/elsewhere")
        recorder.receive(stayed, 200, emptyList(), finalUrl = "https://api.test/b")

        assertEquals(listOf(HttpHeader(NetworkRecorder.FINAL_URL_HEADER, "https://api.test/elsewhere")), transaction(moved).responseHeaders)
        assertTrue(transaction(stayed).responseHeaders.isEmpty())
    }

    @Test
    fun aFollowedHopIsCompletedWithWhereItWent() {
        val id = recorder.begin("GET", "https://api.test/a", emptyList())
        recorder.receive(id, 302, listOf("Location" to "/b"))

        recorder.finishHop(id, redirectedTo = "https://api.test/b", endDate = clock.now + 40.milliseconds)

        val hop = transaction(id)
        assertEquals(HttpTransaction.State.Completed, hop.state)
        assertEquals("https://api.test/b", hop.redirectedTo)
        assertEquals(0.04, hop.duration)
        assertNull(hop.errorDescription)
    }

    @Test
    fun aMockedTransactionNamesItsRule() {
        val rule = MockRule(Uuid.random(), urlPattern = "*", body = ByteString(byteArrayOf(1, 2)))

        val id = recorder.begin("GET", "https://api.test", emptyList(), mockRuleId = rule.id)

        assertEquals(rule.id, transaction(id).mockRuleId)
    }

    @Test
    fun theHistoryIsBoundedByCount() {
        repeat(NetworkRecorder.MAXIMUM_TRANSACTIONS + 5) { recorder.begin("GET", "https://api.test/$it", emptyList()) }

        val history = recorder.transactions.history()
        assertEquals(NetworkRecorder.MAXIMUM_TRANSACTIONS, history.size)
        assertEquals("https://api.test/5", history.first().url)
    }

    private fun transaction(id: Uuid): HttpTransaction = requireNotNull(recorder.transactions.element(id))
}
