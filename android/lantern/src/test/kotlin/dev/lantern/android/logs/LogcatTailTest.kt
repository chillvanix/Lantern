//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import java.io.PipedInputStream
import java.io.PipedOutputStream
import java.util.Collections
import java.util.concurrent.CopyOnWriteArrayList
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlin.time.Duration
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Duration.Companion.seconds
import kotlin.time.Instant
import kotlin.time.TimeSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout

/** The supervised `logcat`: restarted where it left off, after a growing pause, and ended on cancel. */
class LogcatTailTest {
    private val start = Instant.fromEpochMilliseconds(1_000)
    private val received: MutableList<LogcatRecord> = Collections.synchronizedList(mutableListOf())

    @Test
    fun handsOverEveryRecord() = runBlocking<Unit> {
        val records = listOf(logcatRecord("one", millis = 2_000), logcatRecord("two", millis = 2_100))
        val launcher = ScriptedLauncher(listOf(output(records)))

        tail(launcher).runUntil { received.size == 2 }

        assertEquals(records, received.toList())
    }

    /** logcat is killed: the next one starts a little before the last line, and nothing repeats. */
    @Test
    fun aDeadLogcatIsReplacedWithoutLosingOrRepeatingLines() = runBlocking<Unit> {
        val one = logcatRecord("one", millis = 2_000)
        val two = logcatRecord("two", millis = 2_500)
        val three = logcatRecord("three", millis = 2_600)
        // The second logcat returns the overlap again, as `-T` makes it.
        val launcher = ScriptedLauncher(listOf(output(one, two), output(two, three)))

        tail(launcher).runUntil { received.size == 3 }

        assertEquals(listOf(one, two, three), received.toList())
        assertEquals(listOf(start, Instant.fromEpochMilliseconds(1_500)), launcher.launches.take(2))
    }

    @Test
    fun aLogcatThatWontStartIsTriedAgain() = runBlocking<Unit> {
        val record = logcatRecord("finally", millis = 2_000)
        val launcher = ScriptedLauncher(listOf(null, null, output(record)))

        tail(launcher).runUntil { received.isNotEmpty() }

        assertEquals(listOf(record), received.toList())
    }

    @Test
    fun aGarbledStreamIsReplacedToo() = runBlocking<Unit> {
        val record = logcatRecord("after the garbage", millis = 2_000)
        val launcher = ScriptedLauncher(listOf("garbage!".encodeToByteArray(), output(record)))

        tail(launcher).runUntil { received.isNotEmpty() }

        assertEquals(listOf(record), received.toList())
    }

    @Test
    fun pausesLongerAfterEachFailureInARow() = runBlocking<Unit> {
        val launcher = ScriptedLauncher(List(4) { null })

        tail(launcher, firstRestartDelay = 40.milliseconds).runUntil { launcher.launches.size == 4 }

        val pauses = launcher.launchMarks.zipWithNext { earlier, later -> later - earlier }
        assertTrue(pauses[1] > pauses[0] && pauses[2] > pauses[1], "pauses were $pauses")
    }

    @Test
    fun cancellingEndsTheLogcatProcess() = runBlocking<Unit> {
        val pipe = PipedOutputStream()
        val process = object : LogcatProcess {
            override val output: InputStream = PipedInputStream(pipe)
            var isClosed = false

            override fun close() {
                isClosed = true
                pipe.close() // as killing logcat closes its end of the pipe
            }
        }
        val reading = launch { LogcatTail({ process }, LogcatCursor(start)).run { } }
        delay(100)

        withTimeout(5.seconds) { reading.cancelAndJoin() }

        assertTrue(process.isClosed)
    }

    private fun tail(launcher: LogcatLauncher, firstRestartDelay: Duration = 10.milliseconds) =
        LogcatTail(launcher, LogcatCursor(start, overlap = 1.seconds), firstRestartDelay = firstRestartDelay, io = Dispatchers.IO)

    private suspend fun LogcatTail.runUntil(condition: () -> Boolean) = kotlinx.coroutines.coroutineScope {
        val reading = launch { this@runUntil.run { received += it } }
        withTimeout(10.seconds) {
            while (!condition()) delay(10)
        }
        reading.cancelAndJoin()
    }

    private fun output(vararg records: LogcatRecord) = output(records.toList())

    private fun output(records: List<LogcatRecord>) = LogcatBytes.encode(records)

    /**
     * Each launch plays the next script: what the process prints before it exits, or `null`
     * for a launch that fails. After the last script, every launch fails.
     */
    private class ScriptedLauncher(scripts: List<ByteArray?>) : LogcatLauncher {
        private val remaining = ArrayDeque(scripts)
        val launches = CopyOnWriteArrayList<Instant>()
        val launchMarks = CopyOnWriteArrayList<TimeSource.Monotonic.ValueTimeMark>()

        override fun launch(since: Instant): LogcatProcess {
            launches += since
            launchMarks += TimeSource.Monotonic.markNow()
            val output = remaining.removeFirstOrNull() ?: throw IOException("logcat didn't start")
            return object : LogcatProcess {
                override val output: InputStream = ByteArrayInputStream(output)

                override fun close() = Unit
            }
        }
    }
}
