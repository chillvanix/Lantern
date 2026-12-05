//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host.agent

import dev.lantern.host.Adb
import java.io.IOException
import java.nio.file.Files
import kotlin.time.Duration.Companion.minutes

/** Where the agent is on the device once installed, as `am` takes it: `<library>=<bundle>`. */
public data class InstalledAgent(public val library: String, public val bundle: String) {
    /** The agent and its option, the argument of `--attach-agent-bind` and `attach-agent`. */
    public val attachArgument: String get() = "$library=$bundle"
}

/**
 * Copies the agent into an app's own data directory, `code_cache/lantern/`, the one place both
 * the app's linker namespace and its class loaders accept code from (Android Studio puts its
 * agents there too), and which Android empties when the app is updated.
 *
 * adb can't write there itself, so the files go through `/data/local/tmp` and are copied in by
 * `run-as`, which runs as the app and works only for debuggable apps. The bundle ends up
 * read-only, which Android 14 requires of code an app loads at runtime.
 */
internal class AgentInstaller(private val adb: Adb, private val bundle: AgentBundle) {
    fun install(serial: String, packageName: String, abi: String): InstalledAgent {
        val staging = "$STAGING_PARENT/lantern-agent-$packageName"
        val localDirectory = Files.createTempDirectory("lantern-agent").toFile()
        try {
            val library = bundle.extractNativeAgent(abi, localDirectory)
            adb.run("-s", serial, "push", library.path, "$staging/${AgentBundle.NATIVE_AGENT}", timeout = PUSH_TIMEOUT)
            adb.run("-s", serial, "push", bundle.file.path, "$staging/${AgentBundle.FILE_NAME}", timeout = PUSH_TIMEOUT)
            val dataDirectory = adb.shell(serial, "run-as $packageName sh -c '${copyScript(staging)}'").trim().lines().last()
            return InstalledAgent(
                library = "$dataDirectory/$INSTALL_DIRECTORY/${AgentBundle.NATIVE_AGENT}",
                bundle = "$dataDirectory/$INSTALL_DIRECTORY/${AgentBundle.FILE_NAME}",
            )
        } finally {
            localDirectory.deleteRecursively()
            removeQuietly(serial, staging)
        }
    }

    /**
     * Run by the app's own user, in its data directory: replaces any earlier agent, makes the
     * files read-only, and prints the data directory, which `am` needs as an absolute path.
     */
    private fun copyScript(staging: String): String = listOf(
        "rm -rf $INSTALL_DIRECTORY",
        "mkdir -p $INSTALL_DIRECTORY",
        "cp $staging/${AgentBundle.NATIVE_AGENT} $staging/${AgentBundle.FILE_NAME} $INSTALL_DIRECTORY/",
        "chmod 400 $INSTALL_DIRECTORY/${AgentBundle.NATIVE_AGENT} $INSTALL_DIRECTORY/${AgentBundle.FILE_NAME}",
        "pwd",
    ).joinToString(" && ")

    /** Cleans up after an install, which has succeeded or failed by now: a leftover can't change that. */
    private fun removeQuietly(serial: String, staging: String) {
        try {
            adb.shell(serial, "rm -rf $staging")
        } catch (_: IOException) {
            // Only /data/local/tmp keeps a copy until the next install replaces it.
        }
    }

    companion object {
        /** The app's directory for the agent, relative to its data directory. */
        const val INSTALL_DIRECTORY: String = "code_cache/lantern"

        /** The shell user's scratch folder, which adb can write and run-as can read. */
        private const val STAGING_PARENT = "/data/local/tmp"

        private val PUSH_TIMEOUT = 2.minutes
    }
}
