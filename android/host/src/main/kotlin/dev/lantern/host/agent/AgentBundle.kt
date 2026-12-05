//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host.agent

import java.io.File
import java.io.IOException
import java.util.zip.ZipFile

/**
 * Lantern's agent as `:agent` builds it, `lantern-agent.apk`: the SDK and its libraries as dex,
 * and the native agent for each ABI under `lib/<abi>/`. A host ships this one file and pushes
 * it to apps; it is never installed.
 */
public class AgentBundle(public val file: File) {
    init {
        require(file.isFile) { "No agent bundle at $file; build it with ./gradlew :agent:agentBundle" }
    }

    /** The ABIs the bundle has a native agent for. */
    public val abis: Set<String> by lazy {
        ZipFile(file).use { zip ->
            zip.entries().asSequence()
                .map { it.name }
                .filter { it.startsWith("lib/") && it.endsWith("/$NATIVE_AGENT") }
                .map { it.removePrefix("lib/").removeSuffix("/$NATIVE_AGENT") }
                .toSet()
        }
    }

    /**
     * Writes the native agent for [abi] to [directory] (as [NATIVE_AGENT]) and returns the
     * file: adb pushes files, not entries of an archive.
     *
     * @throws IOException when the bundle has no agent for [abi].
     */
    public fun extractNativeAgent(abi: String, directory: File): File {
        ZipFile(file).use { zip ->
            val entry = zip.getEntry("lib/$abi/$NATIVE_AGENT") ?: throw IOException("The agent bundle has no native agent for $abi")
            val target = File(directory, NATIVE_AGENT)
            zip.getInputStream(entry).use { input -> target.outputStream().use { input.copyTo(it) } }
            return target
        }
    }

    public companion object {
        /** The file name `:agent` gives the bundle, and the name it has on the device. */
        public const val FILE_NAME: String = "lantern-agent.apk"

        /** The native agent's file name, in the bundle and on the device. */
        public const val NATIVE_AGENT: String = "liblantern_agent.so"
    }
}
