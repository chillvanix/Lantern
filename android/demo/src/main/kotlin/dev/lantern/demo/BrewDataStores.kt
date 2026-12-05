//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.demo

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import androidx.datastore.preferences.preferencesDataStore

/**
 * Brew's two DataStores, one of each kind Lantern shows: `brew_settings` is registered with
 * Lantern (MainActivity), so a host can edit it; `brew_cache` isn't, so a host sees it
 * read-only. The delegate keeps one instance per file per process, as DataStore requires.
 */
val Context.brewSettings: DataStore<Preferences> by preferencesDataStore(name = BrewDataStores.SETTINGS)
val Context.brewCache: DataStore<Preferences> by preferencesDataStore(name = BrewDataStores.CACHE)

object BrewDataStores {
    const val SETTINGS = "brew_settings"
    const val CACHE = "brew_cache"
}
