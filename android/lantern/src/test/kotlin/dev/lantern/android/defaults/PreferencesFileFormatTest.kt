//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.byteArrayPreferencesKey
import androidx.datastore.preferences.core.doublePreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.core.stringSetPreferencesKey
import java.io.IOException
import kotlin.test.Test
import kotlin.test.assertContentEquals
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertIs
import kotlinx.coroutines.runBlocking

/** The reader against files written by the real DataStore: every type, and the edges of each. */
class PreferencesFileFormatTest {
    @Test
    fun readsEveryTypeDataStoreWrites() = runBlocking<Unit> {
        TestDataStore().use { store ->
            store.dataStore.edit { preferences ->
                preferences[stringPreferencesKey("name")] = "Olena ☕️"
                preferences[intPreferencesKey("roast")] = -3
                preferences[intPreferencesKey("maxInt")] = Int.MAX_VALUE
                preferences[longPreferencesKey("installedAt")] = Long.MIN_VALUE
                preferences[floatPreferencesKey("volume")] = 0.1f
                preferences[doublePreferencesKey("ratio")] = Double.NaN
                preferences[doublePreferencesKey("tiny")] = Double.MIN_VALUE
                preferences[booleanPreferencesKey("onboarded")] = true
                preferences[booleanPreferencesKey("muted")] = false
                preferences[stringSetPreferencesKey("tags")] = setOf("oat", "decaf", "")
                preferences[stringSetPreferencesKey("none")] = emptySet()
                preferences[byteArrayPreferencesKey("token")] = byteArrayOf(0, -1, 127)
                preferences[stringPreferencesKey("")] = "empty key"
            }

            val values = PreferencesFileFormat.decode(store.file.readBytes())

            assertEquals("Olena ☕️", values["name"])
            assertEquals(-3, values["roast"])
            assertEquals(Int.MAX_VALUE, values["maxInt"])
            assertEquals(Long.MIN_VALUE, values["installedAt"])
            assertEquals(0.1f, values["volume"])
            assertEquals(true, (values["ratio"] as Double).isNaN())
            assertEquals(Double.MIN_VALUE, values["tiny"])
            assertEquals(true, values["onboarded"])
            assertEquals(false, values["muted"])
            assertEquals(setOf("oat", "decaf", ""), values["tags"])
            assertEquals(emptySet<String>(), values["none"])
            assertContentEquals(byteArrayOf(0, -1, 127), assertIs<ByteArray>(values["token"]))
            assertEquals("empty key", values[""])
            assertEquals(13, values.size)
        }
    }

    @Test
    fun typesStayApart() = runBlocking<Unit> {
        TestDataStore().use { store ->
            store.dataStore.edit { preferences ->
                preferences[intPreferencesKey("int")] = 1
                preferences[longPreferencesKey("long")] = 1
                preferences[floatPreferencesKey("float")] = 1f
                preferences[doublePreferencesKey("double")] = 1.0
            }

            val values = PreferencesFileFormat.decode(store.file.readBytes())

            assertIs<Int>(values["int"])
            assertIs<Long>(values["long"])
            assertIs<Float>(values["float"])
            assertIs<Double>(values["double"])
        }
    }

    @Test
    fun anEmptyFileHasNoPreferences() {
        assertEquals(emptyMap(), PreferencesFileFormat.decode(ByteArray(0)))
    }

    @Test
    fun skipsFieldsItDoesntKnow() {
        // An unknown field (15, varint 1) before a valid entry {"a": integer 5}.
        val bytes = byteArrayOf(0x78, 0x01, 0x0A, 0x07, 0x0A, 0x01, 'a'.code.toByte(), 0x12, 0x02, 0x18, 0x05)

        assertEquals(mapOf("a" to 5), PreferencesFileFormat.decode(bytes))
    }

    @Test
    fun refusesABrokenFile() {
        val broken = listOf(
            byteArrayOf(0x0A, 0x7F), // an entry longer than the file
            byteArrayOf(0x0A), // a length that never comes
            byteArrayOf(0x08, 0x01), // the map field with the wrong wire type
            byteArrayOf(0x00), // field number 0
            ByteArray(11) { 0xFF.toByte() }, // a varint longer than ten bytes
        )
        for (bytes in broken) {
            assertFailsWith<IOException>(bytes.joinToString()) { PreferencesFileFormat.decode(bytes) }
        }
    }
}
