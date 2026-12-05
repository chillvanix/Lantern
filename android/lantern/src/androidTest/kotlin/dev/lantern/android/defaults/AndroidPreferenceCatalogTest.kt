//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import android.content.Context
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.preferencesDataStoreFile
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import dev.lantern.protocol.DefaultsEntry
import dev.lantern.protocol.PlistValue
import kotlin.test.AfterTest
import kotlin.test.Test
import kotlin.test.assertContains
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertIs
import kotlin.test.assertNull
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.emptyFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeout
import org.junit.runner.RunWith

/** The suites of a real app's data directory: SharedPreferences files and DataStore files. */
@RunWith(AndroidJUnit4::class)
class AndroidPreferenceCatalogTest {
    private val context: Context = InstrumentationRegistry.getInstrumentation().targetContext
    private val suffix = System.nanoTime()
    private val sharedName = "lantern.catalog.$suffix"
    private val dataStoreName = "catalog_$suffix"
    private val registry = DataStoreRegistry()
    private val catalog = AndroidPreferenceCatalog(context, registry)
    private val dataStoreScope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val dataStore = PreferenceDataStoreFactory.create(scope = dataStoreScope) {
        context.preferencesDataStoreFile(dataStoreName)
    }

    @AfterTest
    fun removeTheFiles() {
        dataStoreScope.cancel()
        context.deleteSharedPreferences(sharedName)
        context.preferencesDataStoreFile(dataStoreName).delete()
    }

    @Test
    fun listsEverySuiteButTheStandardOne() = runBlocking<Unit> {
        context.getSharedPreferences(sharedName, Context.MODE_PRIVATE).edit().putInt("a", 1).commit()
        context.getSharedPreferences("${context.packageName}_preferences", Context.MODE_PRIVATE).edit().putInt("a", 1).commit()
        dataStore.edit { it[stringPreferencesKey("theme")] = "dark" }
        registry.register("registered_only", MemoryOnlyStore)

        val names = catalog.suiteNames()

        assertContains(names, sharedName)
        assertContains(names, "datastore/$dataStoreName")
        assertContains(names, "datastore/registered_only")
        assertFalse("${context.packageName}_preferences" in names)
        assertEquals(names.sorted(), names)
    }

    @Test
    fun theStandardSuiteIsTheDefaultPreferencesFile() = runBlocking<Unit> {
        val standard = context.getSharedPreferences("${context.packageName}_preferences", Context.MODE_PRIVATE)
        standard.edit().putString("lantern.catalog.marker", "$suffix").commit()

        val entries = assertIs<SharedPreferencesStore>(catalog.store(null)).entries()

        assertContains(entries, DefaultsEntry("lantern.catalog.marker", PlistValue.String("$suffix")))
        standard.edit().remove("lantern.catalog.marker").commit()
    }

    @Test
    fun anUnregisteredDataStoreIsReadFromItsFileAndWatched() = runBlocking<Unit> {
        dataStore.edit { it[floatPreferencesKey("volume")] = 0.5f }
        val store = assertIs<DataStoreFileStore>(catalog.store("datastore/$dataStoreName"))
        assertEquals(listOf(DefaultsEntry("volume", PlistValue.Float(0.5f))), store.entries())

        val changes = Channel<Unit>(Channel.UNLIMITED)
        val collector = launch { store.changes.collect { changes.send(it) } }
        // The folder is watched once the flow's producer ran; keep writing until a write is seen.
        withTimeout(5_000) {
            var volume = 0f
            while (changes.tryReceive().isFailure) {
                volume += 0.01f
                dataStore.edit { it[floatPreferencesKey("volume")] = volume }
                delay(50)
            }
        }
        collector.cancel()
    }

    @Test
    fun aRegisteredDataStoreIsUsedInsteadOfTheFile() {
        registry.register(dataStoreName, RegisteredDataStore(dataStoreName, dataStore))

        assertIs<RegisteredDataStore>(catalog.store("datastore/$dataStoreName"))
    }

    @Test
    fun namesThatWouldLeaveTheirFolderHaveNoStore() {
        for (suite in listOf("datastore/../../shared_prefs/x", "datastore/", "datastore/..", "a/b", "")) {
            assertNull(catalog.store(suite), suite)
        }
    }

    /** A registered store that exists only in memory: enough for the catalog to list its name. */
    private object MemoryOnlyStore : PreferenceStore {
        override suspend fun entries(): List<DefaultsEntry> = emptyList()

        override suspend fun set(key: String, value: PlistValue) = Unit

        override suspend fun remove(key: String) = Unit

        override val changes = emptyFlow<Unit>()
    }
}
