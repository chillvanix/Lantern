//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.network.urlconnection

import dev.lantern.android.network.ResponseMocks
import dev.lantern.protocol.MockRule

/**
 * A mock rule's status line and headers, in the shapes `HttpURLConnection` hands them out:
 * by name (the last value wins), by index (index 0 is the status line, whose key is `null`),
 * and as one map.
 */
internal class MockResponseHead(rule: MockRule) {
    val statusCode: Int = rule.statusCode

    /** A mock has no reason phrase, like an HTTP/2 response. */
    val statusLine: String = "HTTP/1.1 ${rule.statusCode}"

    val fields: List<Pair<String, String>> = ResponseMocks.responseHeaders(rule)

    fun value(name: String?): String? =
        if (name == null) statusLine else fields.lastOrNull { (key, _) -> key.equals(name, ignoreCase = true) }?.second

    fun key(index: Int): String? = fields.getOrNull(index - 1)?.first

    fun value(index: Int): String? = if (index == 0) statusLine else fields.getOrNull(index - 1)?.second

    fun asMap(): Map<String?, List<String>> {
        val map = LinkedHashMap<String?, List<String>>()
        map[null] = listOf(statusLine)
        for ((name, values) in fields.groupBy({ it.first }, { it.second })) map[name] = values
        return map
    }
}
