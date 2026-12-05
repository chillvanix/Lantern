//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import dev.lantern.protocol.DefaultsEntry
import dev.lantern.protocol.PlistValue
import java.io.File
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.time.Instant
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import kotlinx.io.bytestring.ByteString

/** A registered DataStore is written with type fidelity; an unregistered file is shown read-only. */
class DataStoreStoresTest {
    @Test
    fun writesEveryKindDataStoreCanHold() = runBlocking<Unit> {
        TestDataStore().use { test ->
            val store = RegisteredDataStore("settings", test.dataStore)
            val values = listOf(
                PlistValue.String("Olena"),
                PlistValue.Integer(-2_147_483_648),
                PlistValue.Long(1L shl 40),
                PlistValue.Float(0.1f),
                PlistValue.Double(0.1),
                PlistValue.Bool(true),
                PlistValue.StringSet(listOf("decaf", "oat")),
                PlistValue.Data(ByteString(1, 2, 3)),
            )
            for ((index, value) in values.withIndex()) store.set("key$index", value)

            val stored = store.entries().associate { it.key to it.value }
            for ((index, value) in values.withIndex()) assertEquals(value, stored["key$index"], value.kind.wireName)
            // The file on disk agrees: what the app reads after a restart.
            assertEquals(stored, readFile(test.file))
        }
    }

    @Test
    fun aNewKindReplacesTheOldType() = runBlocking<Unit> {
        TestDataStore().use { test ->
            test.dataStore.edit { it[intPreferencesKey("launches")] = 3 }
            val store = RegisteredDataStore("settings", test.dataStore)

            store.set("launches", PlistValue.Long(3_000_000_000))

            val preferences = test.dataStore.data.first()
            assertEquals(3_000_000_000, preferences[longPreferencesKey("launches")])
            assertEquals(listOf(DefaultsEntry("launches", PlistValue.Long(3_000_000_000))), store.entries())
        }
    }

    @Test
    fun refusesWhatItCantHoldAndChangesNothing() = runBlocking<Unit> {
        TestDataStore().use { test ->
            test.dataStore.edit { it[stringPreferencesKey("theme")] = "dark" }
            val store = RegisteredDataStore("settings", test.dataStore)

            val tooBig = assertFailsWith<PreferenceWriteException> { store.set("theme", PlistValue.Integer(1L shl 31)) }
            assertContains(tooBig.message.orEmpty(), "doesn't fit in an integer")
            val date = assertFailsWith<PreferenceWriteException> { store.set("theme", PlistValue.Date(Instant.fromEpochMilliseconds(0))) }
            assertEquals("DataStore can't store a date value.", date.message)
            assertFailsWith<PreferenceWriteException> { store.set("theme", PlistValue.Array(emptyList())) }
            assertFailsWith<PreferenceWriteException> { store.set("theme", PlistValue.Dictionary(emptyMap())) }

            assertEquals(listOf(DefaultsEntry("theme", PlistValue.String("dark"))), store.entries())
        }
    }

    @Test
    fun removesAKeyOfAnyType() = runBlocking<Unit> {
        TestDataStore().use { test ->
            test.dataStore.edit { it[longPreferencesKey("installedAt")] = 1 }
            val store = RegisteredDataStore("settings", test.dataStore)

            store.remove("installedAt")

            assertEquals(emptyList(), store.entries())
        }
    }

    @Test
    fun reportsTheAppsOwnChanges() = runBlocking<Unit> {
        TestDataStore().use { test ->
            test.dataStore.edit { it[intPreferencesKey("roast")] = 1 }
            val store = RegisteredDataStore("settings", test.dataStore)
            val emissions = Channel<Unit>(Channel.UNLIMITED)
            val collector = launch { store.changes.collect { emissions.send(it) } }
            withTimeout(5_000) { emissions.receive() } // Collecting: the current value.

            test.dataStore.edit { it[intPreferencesKey("roast")] = 2 }

            withTimeout(5_000) { emissions.receive() }
            collector.cancel()
        }
    }

    @Test
    fun anUnregisteredFileIsReadOnly() = runBlocking<Unit> {
        TestDataStore().use { test ->
            test.dataStore.edit { it[stringPreferencesKey("theme")] = "dark" }
            val store = DataStoreFileStore("settings", test.file, changes = emptyFlow())

            assertEquals(listOf(DefaultsEntry("theme", PlistValue.String("dark"))), store.entries())
            val refusal = assertFailsWith<PreferenceWriteException> { store.set("theme", PlistValue.String("light")) }
            assertContains(refusal.message.orEmpty(), "Lantern.registerDataStore(\"settings\"")
            assertFailsWith<PreferenceWriteException> { store.remove("theme") }
        }
    }

    @Test
    fun aFileNotWrittenYetIsEmpty() = runBlocking<Unit> {
        val store = DataStoreFileStore("missing", File("/nonexistent/missing.preferences_pb"), changes = emptyFlow())

        assertEquals(emptyList(), store.entries())
    }

    private fun readFile(file: File): Map<String, PlistValue?> =
        PreferencesFileFormat.decode(file.readBytes()).mapValues { (_, value) -> PreferenceValues.toPlistValue(value) }
}
