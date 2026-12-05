//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.defaults

import java.util.concurrent.ConcurrentHashMap

/**
 * The DataStores an app handed to Lantern, by file name. It outlives runtimes — an app
 * registers once, typically before Lantern starts or while it is stopped — so it belongs to
 * the process, not to one [dev.lantern.android.runtime.LanternRuntime].
 *
 * It holds [PreferenceStore]s rather than DataStores, so nothing outside [RegisteredDataStore]
 * ever names a DataStore class.
 */
internal class DataStoreRegistry {
    private val stores = ConcurrentHashMap<String, PreferenceStore>()

    /** Every registered name, in no particular order. */
    val names: Set<String> get() = stores.keys.toSet()

    /** Registers [store] as the DataStore file `<name>.preferences_pb`; a later call replaces it. */
    fun register(name: String, store: PreferenceStore) {
        require(isValidName(name)) { "A DataStore name is a file name: not empty and without '/' (got \"$name\")" }
        stores[name] = store
    }

    operator fun get(name: String): PreferenceStore? = stores[name]

    companion object {
        /** A name that stays a single file inside `files/datastore`, as `preferencesDataStore(name)` requires. */
        fun isValidName(name: String): Boolean = name.isNotEmpty() && '/' !in name && name != "." && name != ".."
    }
}
