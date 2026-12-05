//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import android.util.Log
import dev.lantern.android.support.ChangeBuffer
import dev.lantern.android.support.ProcessClock
import dev.lantern.protocol.LogEntry
import dev.lantern.protocol.LogLevel
import kotlin.time.Clock
import kotlin.time.Instant
import kotlin.uuid.Uuid

/**
 * Every log line Lantern keeps, from every source (docs/protocol.md §10.4), and the rules for
 * turning each source's lines into [LogEntry]s. It belongs to the process, like the app's
 * calls to `Lantern.log`, and keeps lines only while Lantern runs.
 *
 * Each line is kept once, by the first source that captures it: a line the SDK captured
 * itself (`Lantern.log`, [dev.lantern.android.LanternTree]) is kept at once, and its copy in
 * Logcat is skipped by [echoes].
 */
internal class LogCapture(
    private val isRunning: () -> Boolean,
    private val clock: Clock = Clock.System,
) {
    /** The newest [MAXIMUM_ENTRIES] lines, and those not yet sent to hosts. */
    val entries: ChangeBuffer<Uuid, LogEntry> = ChangeBuffer(capacity = MAXIMUM_ENTRIES, key = LogEntry::id)

    val echoes: EchoSuppressor = EchoSuppressor()

    /**
     * Where reading the app's Logcat left off. It outlives a stop of Lantern, so that starting
     * again repeats no line; the first read starts at the process start.
     */
    val logcatCursor: LogcatCursor by lazy { LogcatCursor(start = ProcessClock.start()) }

    /** The app's package name, every Android entry's `subsystem`; set when Lantern starts. */
    @Volatile
    var subsystem: String = ""

    /**
     * A line the SDK captured itself, which Logcat may show too, as [priority] under [tag].
     *
     * @param level what hosts show; `Lantern.log` has levels Logcat doesn't (notice).
     */
    fun captureOwn(
        priority: Int,
        tag: String,
        message: String,
        origin: LogEntry.Origin,
        location: String?,
        level: LogLevel = LogcatPriority.level(priority),
    ) {
        if (!isRunning()) return
        val now = clock.now()
        echoes.expect(priority, tag, message, now)
        entries.upsert(LogEntry(Uuid.random(), now, level, subsystem, tag, message, origin, location))
    }

    /** A line read from the app's Logcat. */
    fun captureLogcat(record: LogcatRecord) {
        if (record.tag == SDK_TAG || echoes.isEcho(record)) return
        val origin = if (record.tag in STANDARD_OUTPUT_TAGS) LogEntry.Origin.StandardOutput else LogEntry.Origin.Logcat
        val level = LogcatPriority.level(record.priority)
        entries.upsert(LogEntry(Uuid.random(), record.time, level, subsystem, record.tag, record.message, origin))
    }

    companion object {
        /** As on iOS: the newest 5,000 lines (docs/protocol.md §9). */
        const val MAXIMUM_ENTRIES: Int = 5_000

        /** The SDK's own diagnostics, which are about Lantern rather than the app. */
        const val SDK_TAG: String = "Lantern"

        /** The tags under which Android writes `System.out` and `System.err` to Logcat. */
        val STANDARD_OUTPUT_TAGS: Set<String> = setOf("System.out", "System.err")
    }
}

/** Logcat's priorities and Lantern's levels (docs/protocol.md §10.4). */
internal object LogcatPriority {
    fun level(priority: Int): LogLevel = when (priority) {
        Log.VERBOSE, Log.DEBUG -> LogLevel.Debug
        Log.INFO -> LogLevel.Info
        Log.WARN -> LogLevel.Warning
        Log.ERROR -> LogLevel.Error
        // Native code calls this level FATAL (`F` in Logcat); Java's Log calls it ASSERT.
        Log.ASSERT -> LogLevel.Fault
        // 0 (unknown) and 1 (default) never reach the log; treat anything else as plain info.
        else -> LogLevel.Info
    }

    /** The Logcat priority a Lantern level is written with; notice has none of its own. */
    fun priority(level: LogLevel): Int = when (level) {
        LogLevel.Debug -> Log.DEBUG
        LogLevel.Info, LogLevel.Notice -> Log.INFO
        LogLevel.Warning -> Log.WARN
        LogLevel.Error -> Log.ERROR
        LogLevel.Fault -> Log.ASSERT
    }
}
