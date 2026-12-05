//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlin.time.Instant

/**
 * Keeps a line from being shown twice when the SDK captured it itself and Logcat then shows it
 * again: `Lantern.log` writes each message to Logcat too, and an app that plants both
 * [dev.lantern.android.LanternTree] and Timber's `DebugTree` logs every Timber line twice.
 * This is the Android counterpart of the Swift SDK skipping its own subsystem and the
 * unified log's echo on stderr.
 *
 * The SDK announces each line it captured with [expect]; the Logcat reader asks [isEcho]
 * about every line it reads. Times are compared as each line was logged, not as it was read,
 * so a reader that runs behind still recognises an echo.
 *
 * Logcat may cut a long message into pieces: liblog truncates at about 4 KB, and `DebugTree`
 * splits at newlines below 4,000 characters. The pieces arrive in order, so each one consumes
 * the start of what is still expected, and the expectation ends with its last piece.
 *
 * Thread-safe: lines are expected from any thread while the reader asks from its own.
 *
 * @param window how far apart in time a line and its echo may be.
 * @param capacity how many expectations are kept; the oldest go first. An echo that arrives
 *   after its expectation went is shown twice, which is better than growing without bound.
 */
internal class EchoSuppressor(
    private val window: Duration = 2.seconds,
    private val capacity: Int = 1_000,
) {
    private class Expectation(val priority: Int, val tag: String, var remaining: String, val time: Instant)

    private val lock = Any()
    private val expected = ArrayDeque<Expectation>()

    /** Logcat will show this line, logged at [time]: [isEcho] should say so. */
    fun expect(priority: Int, tag: String, message: String, time: Instant) {
        if (message.isEmpty()) return
        synchronized(lock) {
            if (expected.size == capacity) expected.removeFirst()
            expected.addLast(Expectation(priority, tag, message, time))
        }
    }

    /** Whether [record] is (a piece of) a line announced with [expect]; that part is used up. */
    fun isEcho(record: LogcatRecord): Boolean = synchronized(lock) {
        // Expected in the order they were logged, so the expired ones are at the front.
        while (expected.firstOrNull()?.let { it.time < record.time - window } == true) expected.removeFirst()
        val match = expected.firstOrNull { it.matches(record) } ?: return false
        match.remaining = match.remaining.removePrefix(record.message).trimStart('\n')
        if (match.remaining.isEmpty()) expected.remove(match)
        true
    }

    private fun Expectation.matches(record: LogcatRecord): Boolean =
        priority == record.priority && tag == record.tag && record.message.isNotEmpty() &&
            remaining.startsWith(record.message) && record.time - time in -window..window
}
