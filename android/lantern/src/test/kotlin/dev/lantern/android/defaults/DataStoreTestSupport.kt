//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.PreferenceDataStoreFactory
import androidx.datastore.preferences.core.Preferences
import java.io.File
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel

/**
 * A real DataStore of Preferences in a temporary folder, the same library apps use, so the
 * SDK's reader and writer are tested against DataStore's own behaviour and file format.
 */
internal class TestDataStore(name: String = "settings") : AutoCloseable {
    val folder: File = kotlin.io.path.createTempDirectory("LanternDataStore").toFile()
    val file: File = folder.resolve("$name.preferences_pb")
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    val dataStore: DataStore<Preferences> = PreferenceDataStoreFactory.create(scope = scope) { file }

    override fun close() {
        scope.cancel()
        folder.deleteRecursively()
    }
}
