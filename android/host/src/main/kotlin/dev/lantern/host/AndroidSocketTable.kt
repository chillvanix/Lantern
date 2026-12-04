//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host

import dev.lantern.protocol.LanternService

/** A Lantern app's abstract socket: `lantern_<package>_<pid>` (docs/protocol.md §2.3). */
public data class AndroidAppSocket(public val name: String, public val packageName: String, public val pid: Int)

/** Finds Lantern apps in the kernel's table of Unix sockets, `/proc/net/unix`. */
public object AndroidSocketTable {
    /** `__SO_ACCEPTCON`: the socket is listening. */
    private const val LISTENING_FLAGS = "00010000"

    /** `SS_UNCONNECTED`, the state of a listening socket. */
    private const val UNCONNECTED_STATE = "01"

    /**
     * Every listening Lantern socket in [table], the text of `/proc/net/unix`:
     *
     * ```
     * Num       RefCount Protocol Flags    Type St Inode Path
     * 0000000000000000: 00000002 00000000 00010000 0001 01 51234 @lantern_coffee.brew_12345
     * ```
     *
     * The kernel prints an abstract name with a leading `@`. Package names may contain `_`,
     * so the pid is the digits after the *last* one. Hosts identify the app from its hello;
     * the package here is only what the socket name says.
     */
    public fun lanternSockets(table: String): List<AndroidAppSocket> =
        table.lineSequence()
            .drop(1) // The header.
            .mapNotNull(::parseLine)
            .distinct() // A socket can be listed once per network namespace.
            .toList()

    private fun parseLine(line: String): AndroidAppSocket? {
        val fields = line.trim().split(Regex("\\s+"))
        if (fields.size < 8 || fields[3] != LISTENING_FLAGS || fields[5] != UNCONNECTED_STATE) return null
        val name = fields[7].removePrefix("@").takeIf { fields[7].startsWith("@") } ?: return null
        if (!name.startsWith(LanternService.ANDROID_SOCKET_PREFIX)) return null
        val identity = name.removePrefix(LanternService.ANDROID_SOCKET_PREFIX)
        val separator = identity.lastIndexOf('_')
        if (separator <= 0) return null
        val pid = identity.substring(separator + 1).toIntOrNull() ?: return null
        return AndroidAppSocket(name, packageName = identity.substring(0, separator), pid = pid)
    }
}
