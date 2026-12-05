//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host.agent

/**
 * What the agent needs to know about an installed app, read from `dumpsys package <name>`:
 * whether it is debuggable, and the ABI its processes run as.
 *
 * @property primaryAbi the ABI of the app's native code, or `null` for an app without any,
 *   whose processes run as the device's primary ABI.
 */
internal data class PackageFacts(val isDebuggable: Boolean, val primaryAbi: String?) {
    companion object {
        /**
         * Reads [dump], the output of `dumpsys package <packageName>`, which looks like:
         *
         * ```
         *   Package [dev.lantern.demo.nosdk] (5536341):
         *     primaryCpuAbi=arm64-v8a
         *     pkgFlags=[ DEBUGGABLE HAS_CODE ALLOW_CLEAR_USER_DATA ALLOW_BACKUP ]
         * ```
         *
         * The lines that follow the package's own header are its own; the dump of an app
         * without native code says `primaryCpuAbi=null`. Returns `null` when the package
         * isn't installed (dumpsys then prints `Unable to find package`, or no header).
         */
        fun parse(dump: String, packageName: String): PackageFacts? {
            val lines = dump.lineSequence().map(String::trim)
                .dropWhile { !it.startsWith("Package [$packageName]") }
                .toList()
            if (lines.isEmpty()) return null
            val flags = lines.firstOrNull { it.startsWith("pkgFlags=") }.orEmpty()
            val abi = lines.firstOrNull { it.startsWith("primaryCpuAbi=") }?.substringAfter('=')
            return PackageFacts(
                isDebuggable = flags.substringAfter('[').substringBefore(']').split(' ').contains("DEBUGGABLE"),
                primaryAbi = abi?.takeUnless { it.isEmpty() || it == "null" },
            )
        }
    }
}
