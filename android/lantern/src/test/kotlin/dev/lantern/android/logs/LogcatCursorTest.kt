//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.seconds
import kotlin.time.Instant

/** Where Logcat is read again after `logcat` ends, and which lines that read must not repeat. */
class LogcatCursorTest {
    private val start = Instant.fromEpochMilliseconds(1_000)
    private val cursor = LogcatCursor(start, overlap = 1.seconds)

    @Test
    fun theFirstReadStartsAtTheProcessStart() {
        assertEquals(start, cursor.resumeFrom)
    }

    @Test
    fun linesFromBeforeTheProcessStartedAreNotTheApps() {
        assertFalse(cursor.accept(logcatRecord("an earlier process with the same pid", millis = 999)))
    }

    @Test
    fun aRestartReachesBackBeforeTheNewestLine() {
        cursor.accept(logcatRecord("one", millis = 5_000))

        assertEquals(Instant.fromEpochMilliseconds(4_000), cursor.resumeFrom)
    }

    @Test
    fun linesReadAgainAfterARestartAreSkipped() {
        val first = logcatRecord("first", millis = 5_000)
        val second = logcatRecord("second", millis = 5_400)
        assertTrue(cursor.accept(first))
        assertTrue(cursor.accept(second))

        // The new logcat starts at 4.4 s and returns both lines again, then a new one.
        assertFalse(cursor.accept(first))
        assertFalse(cursor.accept(second))
        assertTrue(cursor.accept(logcatRecord("third", millis = 5_500)))
    }

    /** Several threads log in the same instant, and logd may store a burst out of time order. */
    @Test
    fun linesAtTheSameTimeOrOutOfOrderAreAllKept() {
        assertTrue(cursor.accept(logcatRecord("from thread 7", millis = 5_000, tid = 7)))
        assertTrue(cursor.accept(logcatRecord("from thread 8", millis = 5_000, tid = 8)))
        assertTrue(cursor.accept(logcatRecord("stored late", millis = 4_900)))
        assertEquals(Instant.fromEpochMilliseconds(4_000), cursor.resumeFrom)
    }

    @Test
    fun forgetsLinesNoRestartCanReturn() {
        val old = logcatRecord("old", millis = 5_000)
        cursor.accept(old)
        cursor.accept(logcatRecord("much later", millis = 60_000))

        // A restart now begins at 59 s, so the old line can't come back; if it somehow did, it
        // would count as new, which shows the cursor no longer holds it.
        assertTrue(cursor.accept(old))
    }
}
