//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import android.util.Log
import java.io.Closeable
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.util.Locale
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds
import kotlin.time.Instant
import kotlin.time.TimeSource
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

/** A running `logcat` whose binary output is [output]; [close] ends it. */
internal interface LogcatProcess : Closeable {
    val output: InputStream
}

/** Starts `logcat` for the app's own lines logged at or after a time. */
internal fun interface LogcatLauncher {
    @Throws(IOException::class)
    fun launch(since: Instant): LogcatProcess
}

/**
 * Reads the app's own Logcat for as long as it runs, and supervises the `logcat` process that
 * does the reading: when it ends — killed by the system, or a log buffer reset — it starts a
 * new one where the last one left off ([LogcatCursor]), so no line is lost or repeated.
 *
 * A `logcat` that keeps failing is restarted after a growing pause, from [firstRestartDelay]
 * up to [maximumRestartDelay], so a broken device doesn't get a process a second; one that ran
 * for [healthyRun] counts as working again.
 *
 * Reading never ends on its own: [run] returns only when it's cancelled, which also ends the
 * `logcat` process.
 */
internal class LogcatTail(
    private val launcher: LogcatLauncher,
    private val cursor: LogcatCursor,
    private val firstRestartDelay: Duration = 500.milliseconds,
    private val maximumRestartDelay: Duration = 30.seconds,
    private val healthyRun: Duration = 10.seconds,
    private val io: CoroutineDispatcher = Dispatchers.IO,
) {
    /** Hands every new record to [onRecord], on an I/O thread, until cancelled. */
    suspend fun run(onRecord: (LogcatRecord) -> Unit): Nothing {
        var failuresInARow = 0
        while (true) {
            val started = TimeSource.Monotonic.markNow()
            val ending = readUntilEnd(onRecord)
            if (started.elapsedNow() >= healthyRun) failuresInARow = 0
            val pause = restartDelay(failuresInARow++)
            Log.w(LogCapture.SDK_TAG, "Reading Logcat stopped ($ending); starting again in $pause")
            delay(pause)
        }
    }

    /** One `logcat` process from start to end; returns why it ended. */
    private suspend fun readUntilEnd(onRecord: (LogcatRecord) -> Unit): String {
        val process = try {
            withContext(io) { launcher.launch(cursor.resumeFrom) }
        } catch (error: IOException) {
            return "logcat didn't start: ${error.message}"
        }
        return coroutineScope {
            // A read blocked on the pipe ignores cancellation; ending the process ends the read.
            val closer = launch {
                try {
                    awaitCancellation()
                } finally {
                    process.close()
                }
            }
            try {
                withContext(io) {
                    val reader = LogcatBinaryReader(process.output)
                    while (true) {
                        val record = reader.next() ?: break
                        if (cursor.accept(record)) onRecord(record)
                    }
                }
                "logcat exited"
            } catch (error: IOException) {
                "reading failed: ${error.message}"
            } finally {
                closer.cancel()
            }
        }
    }

    private fun restartDelay(failuresInARow: Int): Duration {
        val doubled = firstRestartDelay * (1 shl failuresInARow.coerceAtMost(MAXIMUM_DOUBLINGS))
        return doubled.coerceAtMost(maximumRestartDelay)
    }

    private companion object {
        /** Far enough to reach any sensible maximum, small enough never to overflow. */
        const val MAXIMUM_DOUBLINGS = 16
    }
}

/**
 * The real `logcat`, limited to one process: an app may read its own lines without any
 * permission. Binary output ([LogcatBinaryReader]); the main, system and crash buffers, which
 * hold everything an app logs, `System.out` and its crashes included.
 */
internal class OwnProcessLogcat(private val pid: Int) : LogcatLauncher {
    override fun launch(since: Instant): LogcatProcess {
        val process = ProcessBuilder(command(pid, since))
            .redirectError(File("/dev/null"))
            .start()
        process.outputStream.close() // logcat reads nothing
        return object : LogcatProcess {
            override val output: InputStream = process.inputStream

            override fun close() {
                process.destroy()
            }
        }
    }

    companion object {
        /** `logcat -B --pid=<pid> -b main,system,crash -T <seconds.millis>`. */
        fun command(pid: Int, since: Instant): List<String> {
            val millis = since.toEpochMilliseconds()
            val time = String.format(Locale.ROOT, "%d.%03d", Math.floorDiv(millis, 1_000L), Math.floorMod(millis, 1_000L))
            return listOf("logcat", "-B", "--pid=$pid", "-b", "main,system,crash", "-T", time)
        }
    }
}
