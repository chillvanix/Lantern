//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertTrue
import kotlin.time.TimeSource
import kotlin.uuid.Uuid
import kotlinx.io.bytestring.ByteString

/** The same cases as the Swift side's MockRuleTests: both SDKs must match the same requests. */
class MockRuleTest {
    private fun matches(pattern: String, url: String, method: String? = null, requestMethod: String = "GET"): Boolean =
        MockRule(id = Uuid.random(), method = method, urlPattern = pattern).matches(requestMethod, url)

    @Test
    fun exactUrls() {
        assertTrue(matches("https://api.example.com/todos", "https://api.example.com/todos"))
        assertFalse(matches("https://api.example.com/todos", "https://api.example.com/todos/1"))
        assertTrue(matches("HTTPS://API.example.com/Todos", "https://api.example.com/todos"))
    }

    @Test
    fun wildcards() {
        assertTrue(matches("https://api.example.com/users/*", "https://api.example.com/users/42"))
        assertTrue(matches("https://api.example.com/users/*", "https://api.example.com/users/"))
        assertFalse(matches("https://api.example.com/users/*", "https://api.example.com/users"))
        assertTrue(matches("*/users/*/orders", "https://api.example.com/v2/users/7/orders"))
        assertTrue(matches("*", "https://anything.test/at/all?x=1"))
        assertTrue(matches("https://*.example.com/*", "https://cdn.example.com/a.png"))
        assertFalse(matches("https://*.example.com/*", "https://example.org/a.png"))
    }

    @Test
    fun theQueryIsIgnoredUnlessThePatternHasOne() {
        assertTrue(matches("https://api.example.com/todos", "https://api.example.com/todos?_limit=5"))
        assertTrue(matches("https://api.example.com/todos?_limit=*", "https://api.example.com/todos?_limit=5"))
        assertFalse(matches("https://api.example.com/todos?_limit=10", "https://api.example.com/todos?_limit=5"))
        assertTrue(matches("https://api.example.com/page", "https://api.example.com/page#section"))
    }

    @Test
    fun methods() {
        assertTrue(matches("https://a.test/x", "https://a.test/x", method = "post", requestMethod = "POST"))
        assertFalse(matches("https://a.test/x", "https://a.test/x", method = "POST", requestMethod = "GET"))
        assertTrue(matches("https://a.test/x", "https://a.test/x", method = null, requestMethod = "DELETE"))
    }

    @Test
    fun disabledAndEmptyRulesNeverMatch() {
        assertFalse(MockRule(id = Uuid.random(), isEnabled = false, urlPattern = "*").matches("GET", "https://a.test"))
        assertFalse(MockRule(id = Uuid.random(), urlPattern = "  ").matches("GET", "https://a.test"))
    }

    @Test
    fun theFirstEnabledRuleInListOrderWins() {
        val disabled = MockRule(id = Uuid.random(), isEnabled = false, urlPattern = "*")
        val first = MockRule(id = Uuid.random(), urlPattern = "https://a.test/*")
        val second = MockRule(id = Uuid.random(), urlPattern = "*")
        assertEquals(first, listOf(disabled, first, second).firstMatch("GET", "https://a.test/x"))
    }

    @Test
    fun manyStarsStayFast() {
        val pattern = "*a".repeat(40) + "b"
        val text = "a".repeat(2_000)
        val start = TimeSource.Monotonic.markNow()
        assertFalse(matches(pattern, text))
        assertTrue(start.elapsedNow().inWholeSeconds < 1)
    }

    @Test
    fun rulesSurviveTheWire() {
        val rule = MockRule(
            id = Uuid.random(),
            name = "Empty cart",
            method = "GET",
            urlPattern = "https://a.test/cart",
            statusCode = 204,
            headers = listOf(HttpHeader("X", "1")),
            body = ByteString(byteArrayOf(0, 1, 2)),
            delay = 1.5,
        )

        val decoded = NetworkChannel.decodeHost(NetworkChannel.encodeHost(NetworkHostMessage.SetMocks(listOf(rule))))

        assertEquals(listOf(rule), assertIs<NetworkHostMessage.SetMocks>(decoded).rules)
    }
}
