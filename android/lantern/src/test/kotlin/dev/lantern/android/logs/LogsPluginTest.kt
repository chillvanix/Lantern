//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import android.util.Log
import dev.lantern.android.runtime.PeerId
import dev.lantern.android.runtime.RecordingHub
import dev.lantern.protocol.LogEntry
import dev.lantern.protocol.LogsChannel
import dev.lantern.protocol.LogsDeviceMessage
import dev.lantern.protocol.LogsHostMessage
import java.io.ByteArrayInputStream
import java.io.IOException
import java.io.InputStream
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlin.test.assertTrue
import kotlin.time.Duration.Companion.milliseconds
import kotlin.time.Instant
import kotlinx.coroutines.runBlocking

/** The logs channel: history in chunks, live batches, clearing — and Logcat read while active. */
class LogsPluginTest {
    private val capture = LogCapture(isRunning = { true }).apply { subsystem = "dev.lantern.test" }
    private val hub = RecordingHub()
    private val first = PeerId(1)

    private var plugin = LogsPlugin(capture, logcat = null, coalescing = 10.milliseconds)

    @AfterTest
    fun deactivate() = runBlocking<Unit> {
        plugin.deactivate()
    }

    @Test
    fun aHostGetsTheBufferedLinesWhenItConnects() = runBlocking<Unit> {
        capture.captureOwn(Log.INFO, "Menu", "opened the menu", LogEntry.Origin.Lantern, location = "Menu.kt:3")
        capture.entries.takePending() // already sent to earlier hosts
        plugin.activate(hub)

        plugin.peerDidConnect(first)

        val history = assertIs<LogsDeviceMessage.History>(hub.next().message)
        assertEquals(listOf("opened the menu"), history.entries.map { it.message })
    }

    @Test
    fun aHostConnectingToAnEmptyBufferGetsAnEmptyHistory() = runBlocking<Unit> {
        plugin.activate(hub)

        plugin.peerDidConnect(first)

        val sent = hub.next()
        assertEquals(first, sent.to)
        assertEquals(LogsDeviceMessage.History(emptyList()), sent.message)
    }

    /** Each chunk stays within 2 MiB, estimated as on iOS: the message's bytes plus 256. */
    @Test
    fun aLargeHistoryIsSentInChunks() = runBlocking<Unit> {
        val line = "x".repeat(100_000)
        repeat(50) { capture.captureLogcat(logcatRecord(line, millis = it.toLong())) } // about 5 MB
        capture.entries.takePending()
        plugin.activate(hub)

        plugin.peerDidConnect(first)

        val chunks = mutableListOf<List<LogEntry>>()
        chunks += assertIs<LogsDeviceMessage.History>(hub.next().message).entries
        while (chunks.sumOf { it.size } < 50) chunks += assertIs<LogsDeviceMessage.Append>(hub.next().message).entries
        assertTrue(chunks.size >= 3, "${chunks.size} chunks")
        assertTrue(chunks.all { chunk -> chunk.sumOf(LogsPlugin::estimatedSize) <= LogsPlugin.CHUNK_BUDGET })
    }

    @Test
    fun newLinesReachEveryHostInBatches() = runBlocking<Unit> {
        plugin.activate(hub)

        capture.captureOwn(Log.INFO, "App", "one", LogEntry.Origin.Lantern, location = null)
        capture.captureOwn(Log.INFO, "App", "two", LogEntry.Origin.Lantern, location = null)

        val sent = hub.next()
        assertNull(sent.to)
        assertEquals(listOf("one", "two"), assertIs<LogsDeviceMessage.Append>(sent.message).entries.map { it.message })
    }

    @Test
    fun clearEmptiesTheBufferAndTellsEveryHost() = runBlocking<Unit> {
        capture.captureLogcat(logcatRecord("before"))
        capture.entries.takePending()
        plugin.activate(hub)

        plugin.receive(LogsChannel.encodeHost(LogsHostMessage.Clear), first)

        val sent = hub.next()
        assertNull(sent.to)
        assertEquals(LogsDeviceMessage.Cleared, sent.message)
        assertTrue(capture.entries.history().isEmpty())
    }

    @Test
    fun readsLogcatWhileActive() = runBlocking<Unit> {
        val launcher = LogcatLauncher { _ ->
            object : LogcatProcess {
                override val output: InputStream =
                    ByteArrayInputStream(LogcatBytes.encode(logcatRecord("from Logcat", millis = 5_000)))

                override fun close() = Unit
            }
        }
        val cursor = LogcatCursor(Instant.fromEpochMilliseconds(0))
        plugin = LogsPlugin(capture, LogcatTail(launcher, cursor), coalescing = 10.milliseconds)

        plugin.activate(hub)

        val append = assertIs<LogsDeviceMessage.Append>(hub.next().message)
        assertEquals(LogEntry.Origin.Logcat, append.entries.single().origin)
    }

    @Test
    fun aLogcatThatWontStartDoesNotStopTheChannel() = runBlocking<Unit> {
        plugin = LogsPlugin(capture, LogcatTail({ throw IOException("no logcat here") }, LogcatCursor(Instant.DISTANT_PAST)), 10.milliseconds)
        plugin.activate(hub)

        capture.captureOwn(Log.INFO, "App", "still logging", LogEntry.Origin.Lantern, location = null)

        assertEquals("still logging", assertIs<LogsDeviceMessage.Append>(hub.next().message).entries.single().message)
    }
}
