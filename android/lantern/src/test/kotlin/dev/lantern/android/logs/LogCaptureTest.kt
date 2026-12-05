//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import android.util.Log
import dev.lantern.protocol.LogEntry
import dev.lantern.protocol.LogLevel
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import kotlin.time.Clock
import kotlin.time.Instant

/** How each source's lines become entries (docs/protocol.md §10.4), and which are kept. */
class LogCaptureTest {
    private val now = Instant.fromEpochMilliseconds(10_000)
    private var isRunning = true
    private val capture = LogCapture(isRunning = { isRunning }, clock = object : Clock {
        override fun now() = this@LogCaptureTest.now
    }).apply { subsystem = "dev.lantern.demo" }

    @Test
    fun aLogcatLineBecomesAnEntryOfTheApp() {
        capture.captureLogcat(logcatRecord("User opened the menu", millis = 9_000, tag = "Menu", priority = Log.INFO))

        val entry = capture.entries.history().single()
        assertEquals(Instant.fromEpochMilliseconds(9_000), entry.date)
        assertEquals("dev.lantern.demo", entry.subsystem)
        assertEquals("Menu", entry.category)
        assertEquals("User opened the menu", entry.message)
        assertEquals(LogEntry.Origin.Logcat, entry.origin)
        assertEquals(LogLevel.Info, entry.level)
    }

    @Test
    fun logcatPrioritiesBecomeLevels() {
        val levels = listOf(Log.VERBOSE, Log.DEBUG, Log.INFO, Log.WARN, Log.ERROR, Log.ASSERT).map { priority ->
            capture.captureLogcat(logcatRecord("priority $priority", priority = priority))
            capture.entries.history().last().level
        }

        assertEquals(listOf(LogLevel.Debug, LogLevel.Debug, LogLevel.Info, LogLevel.Warning, LogLevel.Error, LogLevel.Fault), levels)
    }

    /** Android writes `System.out` and `System.err` to Logcat under these tags, at I and W. */
    @Test
    fun systemOutAndSystemErrAreStandardOutput() {
        capture.captureLogcat(logcatRecord("printed", tag = "System.out", priority = Log.INFO))
        capture.captureLogcat(logcatRecord("printed to err", tag = "System.err", priority = Log.WARN))

        val entries = capture.entries.history()
        assertEquals(listOf(LogEntry.Origin.StandardOutput, LogEntry.Origin.StandardOutput), entries.map { it.origin })
        assertEquals(listOf(LogLevel.Info, LogLevel.Warning), entries.map { it.level })
    }

    @Test
    fun theSdksOwnDiagnosticsAreNotTheApps() {
        capture.captureLogcat(logcatRecord("Reading Logcat stopped", tag = LogCapture.SDK_TAG))

        assertTrue(capture.entries.history().isEmpty())
    }

    @Test
    fun aLineTheSdkCapturedIsKeptOnceThoughLogcatShowsItToo() {
        capture.captureOwn(Log.WARN, "Checkout", "Card declined", LogEntry.Origin.Lantern, location = "Checkout.kt:12", level = LogLevel.Warning)
        capture.captureLogcat(logcatRecord("Card declined", millis = now.toEpochMilliseconds(), tag = "Checkout", priority = Log.WARN))

        val entry = capture.entries.history().single()
        assertEquals(LogEntry.Origin.Lantern, entry.origin)
        assertEquals("Checkout.kt:12", entry.location)
        assertEquals(now, entry.date)
    }

    @Test
    fun aLevelLogcatLacksIsKeptAsGiven() {
        capture.captureOwn(Log.INFO, "App", "Sync finished", LogEntry.Origin.Lantern, location = null, level = LogLevel.Notice)

        assertEquals(LogLevel.Notice, capture.entries.history().single().level)
    }

    @Test
    fun nothingIsKeptWhileLanternIsNotRunning() {
        isRunning = false

        capture.captureOwn(Log.INFO, "App", "Not now", LogEntry.Origin.Lantern, location = null)

        assertTrue(capture.entries.history().isEmpty())
    }

    @Test
    fun keepsTheNewestFiveThousandLines() {
        repeat(LogCapture.MAXIMUM_ENTRIES + 10) { index -> capture.captureLogcat(logcatRecord("line $index")) }

        val entries = capture.entries.history()
        assertEquals(LogCapture.MAXIMUM_ENTRIES, entries.size)
        assertEquals("line 10", entries.first().message)
    }
}
