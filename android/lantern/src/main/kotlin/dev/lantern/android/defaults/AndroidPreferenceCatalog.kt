//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import android.content.Context
import dev.lantern.android.support.folderChanges
import java.io.File
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.filter
import kotlinx.coroutines.flow.map

/**
 * The app's suites as docs/protocol.md §7.2 and §10.2 name them:
 *
 * - `null`: the default `SharedPreferences` file, `<package>_preferences`;
 * - `"<name>"`: `shared_prefs/<name>.xml`;
 * - `"datastore/<name>"`: `files/datastore/<name>.preferences_pb`, through the app's own
 *   instance when it registered one ([dataStores]), read-only from the file otherwise.
 *
 * DataStore needs no detection: files are read without it, and its classes are touched only
 * through an instance the app registered — which an app without DataStore can't do.
 */
internal class AndroidPreferenceCatalog(
    private val context: Context,
    private val dataStores: DataStoreRegistry,
) : PreferenceCatalog {
    private val defaultName = "${context.packageName}_preferences"
    private val sharedPreferencesFolder = File(context.dataDir, "shared_prefs")
    private val dataStoreFolder = File(context.filesDir, "datastore")

    override fun suiteNames(): List<String> {
        val sharedPreferences = fileNames(sharedPreferencesFolder, SHARED_PREFERENCES_EXTENSION)
            .filter { it != defaultName }
        val dataStoreNames = fileNames(dataStoreFolder, DATASTORE_EXTENSION) + dataStores.names
        return (sharedPreferences + dataStoreNames.map { DATASTORE_PREFIX + it }).distinct().sorted()
    }

    override fun store(suite: String?): PreferenceStore? = when {
        suite == null -> sharedPreferences(defaultName)
        suite.startsWith(DATASTORE_PREFIX) -> dataStore(suite.removePrefix(DATASTORE_PREFIX))
        else -> sharedPreferences(suite)
    }

    private fun sharedPreferences(name: String): PreferenceStore? {
        // Android refuses a name with a path separator in it; so does Lantern, before asking.
        if (name.isEmpty() || '/' in name) return null
        return SharedPreferencesStore(context.getSharedPreferences(name, Context.MODE_PRIVATE))
    }

    private fun dataStore(name: String): PreferenceStore? {
        // The name becomes a file name: nothing that could leave the datastore folder.
        if (!DataStoreRegistry.isValidName(name)) return null
        dataStores[name]?.let { return it }
        val fileName = name + DATASTORE_EXTENSION
        val changes = folderChanges(dataStoreFolder)
            .filter { it == fileName }
            .map { }
            .buffer(Channel.CONFLATED)
        return DataStoreFileStore(name, File(dataStoreFolder, fileName), changes)
    }

    /** The names of the files in [folder] that end in [extension], without it. */
    private fun fileNames(folder: File, extension: String): List<String> =
        folder.list().orEmpty()
            .filter { it.endsWith(extension) && it.length > extension.length }
            .map { it.removeSuffix(extension) }

    private companion object {
        const val DATASTORE_PREFIX = "datastore/"
        const val SHARED_PREFERENCES_EXTENSION = ".xml"
        const val DATASTORE_EXTENSION = ".preferences_pb"
    }
}
