//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import dev.lantern.protocol.DefaultsEntry
import dev.lantern.protocol.PlistValue
import java.io.File
import java.io.FileNotFoundException
import kotlinx.coroutines.flow.Flow

/**
 * A DataStore file the app hasn't registered with Lantern: shown, but read-only.
 *
 * DataStore allows one instance per file per process, and the app may already have one open,
 * so the SDK never opens a DataStore of its own; it reads the file directly
 * ([PreferencesFileFormat]). Writing behind the app's instance would be lost or corrupt the
 * file, which is why writes are refused with a pointer to `Lantern.registerDataStore`.
 *
 * @param changes when the file changed on disk; the catalog watches the folder.
 */
internal class DataStoreFileStore(
    private val name: String,
    private val file: File,
    override val changes: Flow<Unit>,
) : PreferenceStore {
    override suspend fun entries(): List<DefaultsEntry> {
        val bytes = try {
            file.readBytes()
        } catch (_: FileNotFoundException) {
            // Not written yet, or deleted: an empty suite, as DataStore itself would read it.
            return emptyList()
        }
        return PreferencesFileFormat.decode(bytes).mapNotNull { (key, value) ->
            PreferenceValues.toPlistValue(value)?.let { DefaultsEntry(key, it) }
        }
    }

    override suspend fun set(key: String, value: PlistValue): Unit = throw readOnly()

    override suspend fun remove(key: String): Unit = throw readOnly()

    private fun readOnly() = PreferenceWriteException(
        "The DataStore \"$name\" is read-only in Lantern. To edit it, pass its instance to " +
            "Lantern.registerDataStore(\"$name\", dataStore) when the app creates it.",
    )
}
