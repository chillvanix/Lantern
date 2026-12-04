//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import dev.lantern.protocol.HttpHeader
import dev.lantern.protocol.MockRule
import java.io.IOException
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.uuid.Uuid
import kotlinx.io.bytestring.ByteString

/** Host data is untrusted: what the app does with rules before using them. */
class ResponseMocksTest {
    private val mocks = ResponseMocks()

    @Test
    fun hostDataIsClamped() {
        mocks.replace(
            listOf(
                MockRule(Uuid.random(), urlPattern = "x", statusCode = 9_999, delay = Double.POSITIVE_INFINITY),
                MockRule(Uuid.random(), urlPattern = "y", statusCode = 7, delay = -3.0),
                MockRule(Uuid.random(), urlPattern = "z", delay = 3_600.0),
            ),
        )

        assertEquals(listOf(599, 100, 200), mocks.all.map { it.statusCode })
        assertEquals(listOf(0.0, 0.0, MockRule.MAXIMUM_DELAY_SECONDS), mocks.all.map { it.delay })
    }

    @Test
    fun matchesTheFirstEnabledRule() {
        val rule = MockRule(Uuid.random(), urlPattern = "https://api.test/*")
        mocks.replace(listOf(MockRule(Uuid.random(), isEnabled = false, urlPattern = "*"), rule))

        assertEquals(rule.id, mocks.match("GET", "https://api.test/menu")?.id)
        assertNull(mocks.match("GET", "https://other.test/menu"))
    }

    @Test
    fun contentLengthIsFilledInUnlessTheRuleSetsIt() {
        val body = ByteString("four".encodeToByteArray())

        val filled = ResponseMocks.responseHeaders(MockRule(Uuid.random(), urlPattern = "*", headers = listOf(HttpHeader(" ", "dropped")), body = body))
        val kept = ResponseMocks.responseHeaders(MockRule(Uuid.random(), urlPattern = "*", headers = listOf(HttpHeader("content-length", "9")), body = body))

        assertEquals(listOf("Content-Length" to "4"), filled)
        assertEquals(listOf("content-length" to "9"), kept)
    }

    @Test
    fun aDelayEndsEarlyWhenCancelled() {
        var polls = 0
        assertFailsWith<IOException> { MockDelay.await(seconds = 30.0) { ++polls > 2 } }
    }

    @Test
    fun bodyCaptureKeepsAPrefixAndCountsTheRest() {
        val capture = BodyCapture(limit = 3)
        capture.append("ab".encodeToByteArray())
        capture.append("cdef".encodeToByteArray())

        val body = requireNotNull(capture.toHttpBody("text/plain"))
        assertContentEquals("abc".encodeToByteArray(), body.data.toByteArray())
        assertEquals(6, body.totalSize)
        assertNull(BodyCapture(limit = 3).toHttpBody(null), "an empty body is no body, as on iOS")
    }
}
