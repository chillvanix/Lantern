//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import dev.lantern.protocol.DefaultsEntry
import dev.lantern.protocol.PlistValue
import kotlinx.coroutines.flow.Flow

/**
 * One suite of preferences (docs/protocol.md §7.2): a `SharedPreferences` file or a DataStore
 * file. The [DefaultsPlugin] speaks the protocol; a store only knows its own storage, so a new
 * kind of store never touches the plugin.
 */
internal interface PreferenceStore {
    /** Every key with its value, in no particular order; the plugin sorts. */
    suspend fun entries(): List<DefaultsEntry>

    /**
     * Stores [value] under [key] with exactly the Android type its kind names, replacing
     * whatever type the key held before.
     *
     * @throws PreferenceWriteException when this store can't hold the value or refuses the write.
     */
    suspend fun set(key: String, value: PlistValue)

    /** @throws PreferenceWriteException when this store refuses the write. */
    suspend fun remove(key: String)

    /**
     * Emits after the store changed, whoever changed it. It may also emit once as collection
     * starts, so a collector treats an emission as "read again", not as proof of a change.
     * Collecting is what keeps the observation alive.
     */
    val changes: Flow<Unit>
}

/** Finds the stores of this app: the standard suite, and every other suite a host may fetch. */
internal interface PreferenceCatalog {
    /** Every suite besides the standard one, as `availableSuites` lists them. */
    fun suiteNames(): List<String>

    /**
     * The store behind [suite] (`null` is the standard suite), or `null` when no store can
     * have that name. Asking never creates a file: a suite nobody wrote to is empty.
     */
    fun store(suite: String?): PreferenceStore?
}

/** A write the store couldn't make; the message goes to the host as it is. */
internal class PreferenceWriteException(message: String, cause: Throwable? = null) : Exception(message, cause)
