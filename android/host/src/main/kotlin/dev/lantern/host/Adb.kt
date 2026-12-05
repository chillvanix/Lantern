//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.host

import java.io.File
import java.io.IOException
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds

/** What a finished command printed, and how it exited. */
public data class CommandResult(public val exitCode: Int, public val output: String, public val error: String)

/** Runs an external command: the seam that lets [Adb] be tested without a device. */
public fun interface CommandRunner {
    /** @throws IOException when the command can't be started or doesn't finish within [timeout]. */
    public fun run(command: List<String>, timeout: Duration): CommandResult
}

/** Runs commands as child processes, reading both output streams so neither can fill up and block the child. */
public object ProcessCommandRunner : CommandRunner {
    override fun run(command: List<String>, timeout: Duration): CommandResult {
        val process = ProcessBuilder(command).start()
        var error = ""
        val errorReader = thread(name = "stderr of ${command.first()}") { error = process.errorStream.bufferedReader().readText() }
        val output = process.inputStream.bufferedReader().readText()
        if (!process.waitFor(timeout.inWholeMilliseconds, TimeUnit.MILLISECONDS)) {
            process.destroyForcibly()
            throw IOException("${command.joinToString(" ")} didn't finish within $timeout")
        }
        errorReader.join()
        return CommandResult(process.exitValue(), output, error)
    }
}

/** A device or emulator `adb devices` lists as ready. */
public data class AdbDevice(public val serial: String) {
    public val isEmulator: Boolean get() = serial.startsWith("emulator-")
}

/**
 * The adb commands a host needs to reach Android apps (docs/protocol.md §2.3). Calls block
 * while adb runs: call them off the UI thread.
 */
public class Adb(private val executable: String = locate(), private val runner: CommandRunner = ProcessCommandRunner) {
    /** Devices and emulators that are online and authorized. */
    public fun devices(): List<AdbDevice> =
        run("devices").lineSequence()
            .drop(1) // "List of devices attached"
            .map { it.trim().split(Regex("\\s+")) }
            .filter { it.size >= 2 && it[1] == "device" }
            .map { AdbDevice(it[0]) }
            .toList()

    /** The Lantern apps listening on [serial] right now. */
    public fun lanternSockets(serial: String): List<AndroidAppSocket> =
        AndroidSocketTable.lanternSockets(run("-s", serial, "shell", "cat", "/proc/net/unix"))

    /** Forwards a free local TCP port to [socket]; returns the port to connect to. */
    public fun forward(serial: String, socket: AndroidAppSocket): Int {
        val printed = run("-s", serial, "forward", "tcp:0", "localabstract:${socket.name}").trim()
        return printed.toIntOrNull() ?: throw IOException("adb forward printed \"$printed\", not a port")
    }

    /** Removes a forward made by [forward]; a forward outlives the app, so a host always cleans up. */
    public fun removeForward(serial: String, port: Int) {
        run("-s", serial, "forward", "--remove", "tcp:$port")
    }

    /**
     * Runs [command] in the device's shell and returns what it printed. The command is one
     * string, which the device's `sh` parses: quote what it must not split.
     */
    public fun shell(serial: String, command: String, timeout: Duration = 30.seconds): String =
        run("-s", serial, "shell", command, timeout = timeout)

    /** Runs `adb <arguments>` and returns what it printed. */
    public fun run(vararg arguments: String, timeout: Duration = 30.seconds): String {
        val command = listOf(executable) + arguments
        val result = runner.run(command, timeout)
        if (result.exitCode != 0) throw IOException("${command.joinToString(" ")} failed (${result.exitCode}): ${result.error.trim()}")
        return result.output
    }

    public companion object {
        /** adb from the Android SDK the environment names, else whichever adb is on the PATH. */
        public fun locate(environment: Map<String, String> = System.getenv()): String {
            val name = if (System.getProperty("os.name").startsWith("Windows")) "adb.exe" else "adb"
            return listOf("ANDROID_HOME", "ANDROID_SDK_ROOT")
                .mapNotNull { environment[it] }
                .map { File(it, "platform-tools/$name") }
                .firstOrNull { it.canExecute() }
                ?.path ?: name
        }
    }
}
