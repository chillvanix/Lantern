//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.MutablePreferences
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.core.booleanPreferencesKey
import androidx.datastore.preferences.core.byteArrayPreferencesKey
import androidx.datastore.preferences.core.doublePreferencesKey
import androidx.datastore.preferences.core.edit
import androidx.datastore.preferences.core.floatPreferencesKey
import androidx.datastore.preferences.core.intPreferencesKey
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.datastore.preferences.core.stringPreferencesKey
import androidx.datastore.preferences.core.stringSetPreferencesKey
import dev.lantern.protocol.DefaultsEntry
import dev.lantern.protocol.PlistValue
import java.io.IOException
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.map

/**
 * A DataStore the app handed to Lantern (`Lantern.registerDataStore`): read from its `data`
 * flow and written with `edit`, so the app's own instance sees every change at once.
 *
 * This is the only class that touches DataStore's API. It is loaded only once an app
 * registered an instance, so an app without DataStore never needs those classes.
 */
internal class RegisteredDataStore(
    private val name: String,
    private val dataStore: DataStore<Preferences>,
) : PreferenceStore {
    override suspend fun entries(): List<DefaultsEntry> =
        dataStore.data.first().asMap().mapNotNull { (key, value) ->
            PreferenceValues.toPlistValue(value)?.let { DefaultsEntry(key.name, it) }
        }

    override suspend fun set(key: String, value: PlistValue) {
        edit { preferences ->
            // Keys compare by name only, so this drops a value of any type.
            preferences.remove(stringPreferencesKey(key))
            when (value) {
                is PlistValue.String -> preferences[stringPreferencesKey(key)] = value.value
                is PlistValue.Integer -> preferences[intPreferencesKey(key)] = PreferenceValues.int32(value)
                is PlistValue.Long -> preferences[longPreferencesKey(key)] = value.value
                is PlistValue.Float -> preferences[floatPreferencesKey(key)] = value.value
                is PlistValue.Double -> preferences[doublePreferencesKey(key)] = value.value
                is PlistValue.Bool -> preferences[booleanPreferencesKey(key)] = value.value
                is PlistValue.StringSet -> preferences[stringSetPreferencesKey(key)] = value.values.toSet()
                is PlistValue.Data -> preferences[byteArrayPreferencesKey(key)] = value.value.toByteArray()
                // A transform that throws makes DataStore drop the whole edit: nothing changes.
                else -> throw PreferenceValues.unsupported(value.kind, "DataStore")
            }
        }
    }

    override suspend fun remove(key: String) {
        edit { preferences -> preferences.remove(stringPreferencesKey(key)) }
    }

    /**
     * `data` also repeats its current value to each new collector. That first emission is
     * kept rather than dropped: a change made while collection starts arrives as that very
     * value, and dropping it would lose the change.
     */
    override val changes: Flow<Unit> = dataStore.data.map { }

    private suspend fun edit(transform: suspend (MutablePreferences) -> Unit) {
        try {
            dataStore.edit(transform)
        } catch (error: IOException) {
            throw PreferenceWriteException("The DataStore \"$name\" couldn't save: ${error.message}", error)
        } catch (error: LinkageError) {
            // An app on a DataStore older than the one the SDK compiles against (ByteArray
            // values need 1.1): refuse the write instead of crashing the app.
            throw PreferenceWriteException("This app's DataStore is too old for that value: ${error.message}", error)
        }
    }
}
