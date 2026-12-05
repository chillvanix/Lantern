//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import android.content.SharedPreferences
import dev.lantern.protocol.DefaultsEntry
import dev.lantern.protocol.PlistValue
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.buffer
import kotlinx.coroutines.flow.callbackFlow

/**
 * A `SharedPreferences` file. [preferences] must be the instance `Context.getSharedPreferences`
 * returns: Android keeps one per file and process, so a listener on it hears the app's own
 * writes, and Lantern's writes go through the same in-memory map the app reads.
 */
internal class SharedPreferencesStore(private val preferences: SharedPreferences) : PreferenceStore {
    override suspend fun entries(): List<DefaultsEntry> =
        // getAll() blocks until the file is loaded, which the caller does off the main thread.
        preferences.all.mapNotNull { (key, value) ->
            PreferenceValues.toPlistValue(value)?.let { DefaultsEntry(key, it) }
        }

    override suspend fun set(key: String, value: PlistValue) {
        // A put replaces a value of any type; removing first only makes that explicit.
        val editor = preferences.edit().remove(key)
        when (value) {
            is PlistValue.String -> editor.putString(key, value.value)
            is PlistValue.Integer -> editor.putInt(key, PreferenceValues.int32(value))
            is PlistValue.Long -> editor.putLong(key, value.value)
            is PlistValue.Float -> editor.putFloat(key, value.value)
            is PlistValue.Bool -> editor.putBoolean(key, value.value)
            is PlistValue.StringSet -> editor.putStringSet(key, value.values.toSet())
            // An editor that is never applied changes nothing: a refusal leaves the file as it was.
            else -> throw PreferenceValues.unsupported(value.kind, STORE_NAME)
        }
        // apply(), not commit(): the listener reports the change, and the disk write happens
        // in the background exactly as it does for the app's own writes.
        editor.apply()
    }

    override suspend fun remove(key: String) {
        preferences.edit().remove(key).apply()
    }

    /**
     * `SharedPreferences` holds its listeners weakly; the flow's producer keeps this one
     * alive for exactly as long as somebody collects.
     */
    override val changes: Flow<Unit> = callbackFlow {
        val listener = SharedPreferences.OnSharedPreferenceChangeListener { _, _ -> trySend(Unit) }
        preferences.registerOnSharedPreferenceChangeListener(listener)
        awaitClose { preferences.unregisterOnSharedPreferenceChangeListener(listener) }
    }.buffer(Channel.CONFLATED)

    private companion object {
        const val STORE_NAME = "SharedPreferences"
    }
}
