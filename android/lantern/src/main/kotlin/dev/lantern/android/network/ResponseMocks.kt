//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network

import dev.lantern.protocol.MockRule
import dev.lantern.protocol.firstMatch

/**
 * The mock rules hosts sent: the Kotlin twin of the Swift SDK's `ResponseMocks`.
 *
 * HTTP hooks ask it about every request, on the app's networking threads, so a lookup reads
 * one volatile reference and takes no lock; [replace] swaps the whole list.
 */
internal class ResponseMocks {
    @Volatile
    var all: List<MockRule> = emptyList()
        private set

    /**
     * Replaces every rule. Host data is untrusted: statuses and delays are clamped to what an
     * HTTP response and a debugging session can take (docs/protocol.md §7.3).
     */
    fun replace(rules: List<MockRule>) {
        all = rules.map { it.sanitized() }
    }

    fun removeAll() {
        all = emptyList()
    }

    /** The rule that answers this request instead of the network, if any. */
    fun match(method: String, url: String): MockRule? = all.firstMatch(method, url)

    companion object {
        private const val LOWEST_STATUS = 100
        private const val HIGHEST_STATUS = 599
        private const val CONTENT_LENGTH = "Content-Length"

        /**
         * The headers a rule answers with, in the rule's order. Headers without a name are
         * skipped, and `Content-Length` is filled in unless the rule sets it, as on iOS.
         */
        fun responseHeaders(rule: MockRule): List<Pair<String, String>> {
            val headers = rule.headers.filter { it.name.isNotBlank() }.map { it.name to it.value }
            val hasLength = headers.any { (name, _) -> name.equals(CONTENT_LENGTH, ignoreCase = true) }
            return if (hasLength) headers else headers + (CONTENT_LENGTH to rule.body.size.toString())
        }

        private fun MockRule.sanitized(): MockRule = copy(
            statusCode = statusCode.coerceIn(LOWEST_STATUS, HIGHEST_STATUS),
            delay = if (delay.isFinite()) delay.coerceIn(0.0, MockRule.MAXIMUM_DELAY_SECONDS) else 0.0,
        )
    }
}
