//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.protocol

/** Constants both sides of the wire agree on. */
public object LanternService {
    /** Bumped on every change an older peer can't decode (docs/protocol.md §6). */
    public const val PROTOCOL_VERSION: Int = 3

    /** The prefix of an Android app's abstract socket name, `lantern_<package>_<pid>` (docs/protocol.md §2.3). */
    public const val ANDROID_SOCKET_PREFIX: String = "lantern_"

    /** The kernel's limit for an abstract socket name: `sun_path` minus its leading NUL. */
    public const val ANDROID_SOCKET_NAME_MAXIMUM_LENGTH: Int = 107

    /**
     * The abstract socket an Android app listens on. Should the name not fit, the package is
     * shortened from the start, keeping its most specific part; hosts identify the app
     * from its hello, never from this name.
     */
    public fun androidSocketName(packageName: String, pid: Int): String {
        val suffix = "_$pid"
        val room = ANDROID_SOCKET_NAME_MAXIMUM_LENGTH - ANDROID_SOCKET_PREFIX.length - suffix.length
        val utf8 = packageName.encodeToByteArray()
        // Package names are ASCII (letters, digits, `_` and `.`), so cutting bytes cuts characters.
        val fitted = if (utf8.size <= room) packageName else utf8.copyOfRange(utf8.size - room, utf8.size).decodeToString()
        return ANDROID_SOCKET_PREFIX + fitted + suffix
    }
}

/**
 * Splits into consecutive chunks whose estimated sizes stay within [budget]; an element
 * larger than the budget gets a chunk of its own. Keeps history messages far below the
 * frame limit.
 */
public fun <T> List<T>.chunkedByBudget(budget: Long, size: (T) -> Long): List<List<T>> {
    val chunks = mutableListOf<List<T>>()
    var current = mutableListOf<T>()
    var used = 0L
    for (element in this) {
        val cost = size(element)
        if (current.isNotEmpty() && used + cost > budget) {
            chunks += current
            current = mutableListOf()
            used = 0
        }
        current += element
        used += cost
    }
    if (current.isNotEmpty()) chunks += current
    return chunks
}
