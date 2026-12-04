//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import android.content.Context
import android.content.SharedPreferences
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lantern.protocol.DefaultsEntry
import dev.lantern.protocol.PlistValue
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.time.Instant
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.io.bytestring.ByteString
import org.junit.runner.RunWith

/** Real `SharedPreferences`: every type it stores keeps its type, both ways. */
@RunWith(AndroidJUnit4::class)
class SharedPreferencesStoreTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val name = "lantern.test.${System.nanoTime()}"
    private val preferences: SharedPreferences = context.getSharedPreferences(name, Context.MODE_PRIVATE)
    private val store = SharedPreferencesStore(preferences)

    @AfterTest
    fun deleteTheFile() {
        context.deleteSharedPreferences(name)
    }

    /** A write the way an app makes one. */
    private fun write(changes: SharedPreferences.Editor.() -> Unit) {
        preferences.edit().apply(changes).commit()
    }

    @Test
    fun readsWhatTheAppWroteWithItsType() = runBlocking<Unit> {
        write {
            putString("name", "Olena")
            putInt("roast", 3)
            putLong("installedAt", 1_700_000_000_000)
            putFloat("volume", 0.5f)
            putBoolean("onboarded", true)
            putStringSet("milks", setOf("whole", "oat"))
        }

        val entries = store.entries().associate { it.key to it.value }

        assertEquals(
            mapOf(
                "name" to PlistValue.String("Olena"),
                "roast" to PlistValue.Integer(3),
                "installedAt" to PlistValue.Long(1_700_000_000_000),
                "volume" to PlistValue.Float(0.5f),
                "onboarded" to PlistValue.Bool(true),
                "milks" to PlistValue.StringSet(listOf("oat", "whole")),
            ),
            entries,
        )
    }

    @Test
    fun writesEachKindWithItsAndroidType() = runBlocking<Unit> {
        store.set("roast", PlistValue.Integer(-5))
        store.set("installedAt", PlistValue.Long(5))
        store.set("volume", PlistValue.Float(0.1f))
        store.set("onboarded", PlistValue.Bool(false))
        store.set("name", PlistValue.String("Taras"))
        store.set("milks", PlistValue.StringSet(listOf("soy")))

        // Read back through the typed getters, which throw on any other type.
        assertEquals(-5, preferences.getInt("roast", 0))
        assertEquals(5L, preferences.getLong("installedAt", 0))
        assertEquals(0.1f, preferences.getFloat("volume", 0f))
        assertEquals(false, preferences.getBoolean("onboarded", true))
        assertEquals("Taras", preferences.getString("name", null))
        assertEquals(setOf("soy"), preferences.getStringSet("milks", null))
    }

    @Test
    fun aNewKindReplacesTheOldType() = runBlocking<Unit> {
        write { putInt("launches", 3) }

        store.set("launches", PlistValue.Long(3))

        assertEquals(3L, preferences.getLong("launches", 0))
    }

    @Test
    fun refusesWhatSharedPreferencesCantHoldAndChangesNothing() = runBlocking<Unit> {
        write { putString("theme", "dark") }
        val refused = listOf(
            PlistValue.Integer(Int.MAX_VALUE + 1L),
            PlistValue.Double(0.5),
            PlistValue.Data(ByteString(1)),
            PlistValue.Date(Instant.fromEpochMilliseconds(0)),
            PlistValue.Array(emptyList()),
            PlistValue.Dictionary(emptyMap()),
        )

        for (value in refused) {
            assertFailsWith<PreferenceWriteException>(value.kind.wireName) { store.set("theme", value) }
        }

        assertEquals(listOf(DefaultsEntry("theme", PlistValue.String("dark"))), store.entries())
        val double = assertFailsWith<PreferenceWriteException> { store.set("ratio", PlistValue.Double(0.5)) }
        assertContains(double.message.orEmpty(), "SharedPreferences can't store a double value")
    }

    @Test
    fun removesAKey() = runBlocking<Unit> {
        write { putFloat("volume", 1f) }

        store.remove("volume")

        assertEquals(false, preferences.contains("volume"))
    }

    @Test
    fun reportsTheAppsOwnWrites() = runBlocking<Unit> {
        val changes = Channel<Unit>(Channel.UNLIMITED)
        val collector = launch { store.changes.collect { changes.send(it) } }

        // The listener is registered once the flow's producer has run, which the test can't
        // observe; so the app keeps writing until one of its writes is reported.
        withTimeout(5_000) {
            while (changes.tryReceive().isFailure) {
                write { putLong("tick", System.nanoTime()) }
                delay(20)
            }
        }
        collector.cancel()
    }
}
