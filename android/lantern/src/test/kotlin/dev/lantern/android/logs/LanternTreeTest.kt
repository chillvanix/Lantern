//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.logs

import android.util.Log
import dev.lantern.android.LanternTree
import dev.lantern.protocol.LogEntry
import dev.lantern.protocol.LogLevel
import kotlin.test.AfterTest
import kotlin.test.BeforeTest
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertTrue
import timber.log.Timber

/** Timber's lines through [LanternTree], tagged as `DebugTree` tags them so its copies can be recognised. */
class LanternTreeTest {
    private val capture = LogCapture(isRunning = { true }).apply { subsystem = "dev.lantern.test" }

    /** The tags a real `DebugTree` gives the same calls; it writes nowhere else under JVM tests. */
    private val debugTreeTags = mutableListOf<String>()

    @BeforeTest
    fun plant() {
        Timber.plant(LanternTree(capture))
        Timber.plant(object : Timber.DebugTree() {
            override fun log(priority: Int, tag: String?, message: String, t: Throwable?) {
                debugTreeTags += tag.orEmpty()
            }
        })
    }

    @AfterTest
    fun uprootAll() {
        Timber.uprootAll()
    }

    @Test
    fun aLineCarriesItsLevelOriginAndLocation() {
        Timber.w("Low on beans") // must stay on the line below `location` expects
        val line = Throwable().stackTrace[0].lineNumber - 1

        val entry = capture.entries.history().single()
        assertEquals(LogLevel.Warning, entry.level)
        assertEquals(LogEntry.Origin.Timber, entry.origin)
        assertEquals("Low on beans", entry.message)
        assertEquals("LanternTreeTest.kt:$line", entry.location)
        assertEquals("dev.lantern.test", entry.subsystem)
    }

    @Test
    fun theTagIsTheOneDebugTreeGives() {
        Timber.i("from the class")
        Timber.tag("Checkout").i("with an explicit tag")
        Runnable { Timber.i("from an anonymous class") }.run()

        assertEquals(listOf("LanternTreeTest", "Checkout", "LanternTreeTest"), debugTreeTags.toList())
        assertEquals(debugTreeTags.toList(), capture.entries.history().map { it.category })
    }

    @Test
    fun aThrowableAddsItsStackTrace() {
        Timber.e(IllegalStateException("card_declined"), "Payment failed")

        val entry = capture.entries.history().single()
        assertEquals(LogLevel.Error, entry.level)
        assertTrue(entry.message.startsWith("Payment failed\n"))
        assertContains(entry.message, "java.lang.IllegalStateException: card_declined")
    }

    /** With a `DebugTree` planted too, the line reaches Logcat as well: that copy is not kept again. */
    @Test
    fun debugTreesCopyInLogcatIsAnEcho() {
        Timber.tag("Checkout").i("Order placed")
        val entry = capture.entries.history().single()

        capture.captureLogcat(LogcatRecord(entry.date, pid = 1, tid = 1, priority = Log.INFO, tag = "Checkout", message = "Order placed"))

        assertEquals(listOf(entry), capture.entries.history())
    }
}
