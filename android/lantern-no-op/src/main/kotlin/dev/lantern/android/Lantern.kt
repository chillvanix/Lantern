//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android

import android.content.Context
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import java.net.HttpURLConnection

/**
 * The release-build stand-in for the Lantern SDK: the same API, doing nothing. Every
 * public declaration of `:lantern` has its twin here, so code that calls Lantern compiles
 * in every build type.
 */
public object Lantern {
    @JvmStatic
    @Suppress("UNUSED_PARAMETER") // The signature must match the SDK's.
    public fun start(context: Context) {
        // Release builds never inspect anything.
    }

    @JvmStatic
    public fun stop() {
        // Nothing was started.
    }

    @JvmStatic
    @Suppress("UNUSED_PARAMETER") // The signature must match the SDK's.
    public fun registerDataStore(name: String, dataStore: DataStore<Preferences>) {
        // Nothing inspects the DataStore, so nothing keeps a reference to it.
    }

    /** Returns [connection] itself: nothing records it. */
    @JvmStatic
    public fun track(connection: HttpURLConnection): HttpURLConnection = connection

    /** Does nothing: release builds write nothing to Lantern, nor to Logcat on its behalf. */
    @JvmStatic
    @JvmOverloads
    @Suppress("UNUSED_PARAMETER") // The signature must match the SDK's.
    public fun log(message: String, level: LogLevel = LogLevel.Info, category: String = DEFAULT_CATEGORY) {
        // Release builds never log through Lantern.
    }

    public const val DEFAULT_CATEGORY: String = "App"

    @JvmStatic
    public val isRunning: Boolean get() = false
}
