//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

import dev.lantern.protocol.coding.WireDataSerializer
import dev.lantern.protocol.coding.WireDoubleSerializer
import dev.lantern.protocol.coding.WireUuidSerializer
import kotlin.uuid.Uuid
import kotlinx.io.bytestring.ByteString
import kotlinx.serialization.Serializable

/**
 * A canned response the app gives instead of going to the network, like Charles's Map Local.
 *
 * The host owns the rules and sends the whole list ([NetworkHostMessage.SetMocks]) on every
 * connect and change. The app applies the first enabled rule that [matches] a request.
 */
@Serializable
public data class MockRule(
    @Serializable(with = WireUuidSerializer::class) public val id: Uuid,
    public val isEnabled: Boolean = true,
    /** What the host shows in its list; may be empty. */
    public val name: String = "",
    /** `null` matches any method. Compared case-insensitively. */
    public val method: String? = null,
    /**
     * A URL where `*` stands for any run of characters, e.g. `https://api.example.com/users/` followed by `*`.
     * Without a `?`, the request's query string is ignored. Case-insensitive.
     */
    public val urlPattern: String,
    public val statusCode: Int = 200,
    public val headers: List<HttpHeader> = emptyList(),
    @Serializable(with = WireDataSerializer::class) public val body: ByteString = ByteString(),
    /** Seconds to wait before answering, to try out loading states. Apps clamp it to 0…[MAXIMUM_DELAY_SECONDS]. */
    @Serializable(with = WireDoubleSerializer::class) public val delay: Double = 0.0,
) {
    /** Whether this rule answers a request (docs/protocol.md §7.3, "Matching"). */
    public fun matches(method: String, url: String): Boolean {
        if (!isEnabled) return false
        if (this.method != null && !this.method.equals(method, ignoreCase = true)) return false
        val pattern = urlPattern.trim()
        if (pattern.isEmpty()) return false
        var candidate = url.substringBefore('#')
        if ('?' !in pattern) candidate = candidate.substringBefore('?')
        return globMatches(pattern.lowercase(), candidate.lowercase())
    }

    public companion object {
        /** The longest delay a rule may ask for: a typo shouldn't hang a request for an hour. */
        public const val MAXIMUM_DELAY_SECONDS: Double = 60.0
    }
}

/** The first enabled rule for this request, in list order. */
public fun List<MockRule>.firstMatch(method: String, url: String): MockRule? = firstOrNull { it.matches(method, url) }

/**
 * `*` matches any run of characters, including none; every other character matches itself.
 * Greedy with a single backtrack point — the last star — so the work stays linear in
 * practice instead of exponential in the number of stars.
 */
internal fun globMatches(pattern: String, text: String): Boolean {
    var next = 0
    var position = 0
    var star = -1
    var resume = 0
    while (position < text.length) {
        when {
            next < pattern.length && pattern[next] == '*' -> {
                star = next
                resume = position
                next += 1
            }
            next < pattern.length && pattern[next] == text[position] -> {
                next += 1
                position += 1
            }
            star >= 0 -> {
                next = star + 1
                resume += 1
                position = resume
            }
            else -> return false
        }
    }
    while (next < pattern.length && pattern[next] == '*') next += 1
    return next == pattern.length
}
