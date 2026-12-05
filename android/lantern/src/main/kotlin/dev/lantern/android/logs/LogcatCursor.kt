//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlin.time.Instant

/**
 * Where to resume reading Logcat after the `logcat` process ends, so that a restart neither
 * loses lines nor delivers one twice — the same approach as the Swift SDK's `SystemLogPoller`.
 *
 * "Everything after the newest line seen" would lose lines: several threads can log within
 * the same instant, and the log daemon doesn't always store a burst in time order. So a
 * restart reaches back [overlap] before the newest line seen, and [accept] skips the lines
 * already delivered, remembered for as long as a restart can still return them.
 *
 * Not thread-safe: one reader uses it at a time.
 *
 * @param start where the first read begins: the process start, so lines logged before
 *   Lantern started are kept too.
 */
internal class LogcatCursor(private val start: Instant, private val overlap: Duration = 1.seconds) {
    private var newest: Instant? = null

    /** Recently delivered records, roughly oldest first (the order they arrived). */
    private val delivered = LinkedHashSet<LogcatRecord>()

    /** The time to give `logcat -T` for the next run. */
    val resumeFrom: Instant get() = newest?.minus(overlap) ?: start

    /** Whether [record] is new; if so, it counts as delivered from now on. */
    fun accept(record: LogcatRecord): Boolean {
        if (record.time < start) return false
        if (!delivered.add(record)) return false
        val newest = newest
        if (newest == null || record.time > newest) {
            this.newest = record.time
            forgetOlderThan(record.time - overlap * 2)
        }
        return true
    }

    /** Lines that far back can't come again: the next run starts later than they were logged. */
    private fun forgetOlderThan(horizon: Instant) {
        val iterator = delivered.iterator()
        while (iterator.hasNext() && iterator.next().time < horizon) iterator.remove()
    }
}
