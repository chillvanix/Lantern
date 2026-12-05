//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import android.content.Context
import android.os.Process
import android.util.Log
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lantern.android.InstrumentedHost
import dev.lantern.android.Lantern
import dev.lantern.android.LanternTree
import dev.lantern.android.LogLevel
import dev.lantern.protocol.LogEntry
import dev.lantern.protocol.LogLevel as WireLogLevel
import dev.lantern.protocol.LogsChannel
import dev.lantern.protocol.LogsDeviceMessage
import dev.lantern.protocol.PluginId
import java.io.File
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertTrue
import kotlin.time.Duration
import kotlin.time.Duration.Companion.seconds
import kotlin.uuid.Uuid
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.runner.RunWith
import timber.log.Timber

/**
 * The logs inspector on a real Android: every source an app logs through reaches a host over
 * the SDK's socket — `Lantern.log`, Logcat (read by a real `logcat` child process),
 * `System.out`/`System.err` and Timber — each line once, with its level, and the `logcat`
 * process comes back when it is killed.
 */
@RunWith(AndroidJUnit4::class)
class LogsOverSocketTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val marker = "lantern-test-${System.nanoTime()}"
    private val connection = InstrumentedHost.connect(context)
    /** By id, as hosts keep them: a line logged while a host connects may come in history and in an append. */
    private val received = LinkedHashMap<Uuid, LogEntry>()
    private val collecting = CoroutineScope(Dispatchers.IO).apply {
        launch {
            connection.incoming.collect { envelope ->
                if (envelope.plugin != PluginId.Logs) return@collect
                val entries = when (val message = LogsChannel.decodeDevice(envelope)) {
                    is LogsDeviceMessage.History -> message.entries
                    is LogsDeviceMessage.Append -> message.entries
                    LogsDeviceMessage.Cleared -> emptyList()
                }
                synchronized(received) {
                    for (entry in entries) if (marker in entry.message) received[entry.id] = entry
                }
            }
        }
    }

    @AfterTest
    fun cleanUp() {
        Timber.uprootAll()
        collecting.cancel()
        connection.close()
    }

    @Test
    fun everySourceArrivesOnceWithItsLevel() = runBlocking<Unit> {
        Timber.plant(Timber.DebugTree()) // so that Timber's lines reach Logcat too
        Timber.plant(LanternTree())

        Lantern.log("$marker lantern", LogLevel.Warning, category = "Checkout")
        Log.d("Menu", "$marker logcat debug")
        Log.e("Checkout", "$marker logcat error", IllegalStateException("card_declined"))
        Log.println(Log.ASSERT, "Database", "$marker logcat assert")
        println("$marker stdout")
        System.err.println("$marker stderr")
        Timber.tag("Cart").i("$marker timber")

        val entries = awaitEntries(count = 7)
        delay(3_000) // longer than the echo window: a copy would have arrived by now
        assertEquals(entries, snapshot(), "no line arrived twice")

        val bySource = entries.associateBy { it.message.substringAfter("$marker ").substringBefore('\n') }
        bySource.getValue("lantern").expect(LogEntry.Origin.Lantern, WireLogLevel.Warning, "Checkout")
        bySource.getValue("logcat debug").expect(LogEntry.Origin.Logcat, WireLogLevel.Debug, "Menu")
        bySource.getValue("logcat error").expect(LogEntry.Origin.Logcat, WireLogLevel.Error, "Checkout")
        bySource.getValue("logcat assert").expect(LogEntry.Origin.Logcat, WireLogLevel.Fault, "Database")
        bySource.getValue("stdout").expect(LogEntry.Origin.StandardOutput, WireLogLevel.Info, "System.out")
        bySource.getValue("stderr").expect(LogEntry.Origin.StandardOutput, WireLogLevel.Warning, "System.err")
        bySource.getValue("timber").expect(LogEntry.Origin.Timber, WireLogLevel.Info, "Cart")

        assertContains(bySource.getValue("logcat error").message, "java.lang.IllegalStateException: card_declined")
        assertEquals("LogsOverSocketTest.kt", bySource.getValue("lantern").location?.substringBefore(':'))
        assertEquals("LogsOverSocketTest.kt", bySource.getValue("timber").location?.substringBefore(':'))
        assertTrue(entries.all { it.subsystem == context.packageName })
    }

    /** The system may kill `logcat` (or a log buffer may be cleared); Lantern starts a new one. */
    @Test
    fun aKilledLogcatIsReplacedAndRepeatsNothing() = runBlocking<Unit> {
        Log.i("Menu", "$marker before")
        awaitEntries(count = 1)
        val logcat = assertNotNull(childLogcat(), "Lantern's logcat process")

        Process.killProcess(logcat)
        waitFor(10.seconds) { childLogcat().let { it != null && it != logcat } }
        Log.i("Menu", "$marker after")

        val entries = awaitEntries(count = 2)
        delay(2_000)
        assertEquals(listOf("$marker before", "$marker after"), snapshot().map { it.message })
        assertEquals(entries, snapshot())
    }

    private fun LogEntry.expect(origin: LogEntry.Origin, level: WireLogLevel, category: String) {
        assertEquals(origin, this.origin, message)
        assertEquals(level, this.level, message)
        assertEquals(category, this.category, message)
    }

    private fun snapshot(): List<LogEntry> = synchronized(received) { received.values.toList() }

    private suspend fun awaitEntries(count: Int): List<LogEntry> {
        waitFor(15.seconds) { snapshot().size >= count }
        return snapshot()
    }

    private suspend fun waitFor(timeout: Duration, condition: () -> Boolean) = withTimeout(timeout) {
        while (!condition()) delay(50)
    }

    /** The pid of this process's `logcat` child, from `/proc` (an app sees its own processes). */
    private fun childLogcat(): Int? {
        val myPid = Process.myPid()
        return File("/proc").listFiles().orEmpty().mapNotNull { it.name.toIntOrNull() }.firstOrNull { pid ->
            val stat = runCatching { File("/proc/$pid/stat").readText() }.getOrNull() ?: return@firstOrNull false
            // "<pid> (<comm>) <state> <ppid> …": the name may hold spaces, so read after its ')'.
            val comm = stat.substringAfter('(').substringBeforeLast(')')
            val parent = stat.substringAfterLast(") ").split(' ')[1].toIntOrNull()
            comm == "logcat" && parent == myPid
        }
    }
}
