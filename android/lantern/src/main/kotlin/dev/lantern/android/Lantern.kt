//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android

import android.content.Context
import android.util.Log
import androidx.datastore.core.DataStore
import androidx.datastore.preferences.core.Preferences
import dev.lantern.android.defaults.DataStoreRegistry
import dev.lantern.android.defaults.RegisteredDataStore
import dev.lantern.android.network.NetworkCapture
import dev.lantern.android.network.NetworkRecorder
import dev.lantern.android.network.ResponseMocks
import dev.lantern.android.runtime.AndroidRuntime
import dev.lantern.android.runtime.BuildGuard
import dev.lantern.android.runtime.Launcher
import dev.lantern.android.runtime.StartResult

/**
 * Lantern lets the Lantern host app (Mac or Windows) look inside your running Android app.
 *
 * It starts by itself with the app process, through AndroidX Startup: adding the debug
 * dependency is all the setup there is.
 *
 * ```kotlin
 * dependencies {
 *     debugImplementation("dev.lantern:lantern:0.5.0")
 *     releaseImplementation("dev.lantern:lantern-no-op:0.5.0")
 * }
 * ```
 *
 * The app listens on a local abstract socket that a host reaches through `adb`; it needs no
 * permission, and it accepts connections only from adb and from the app itself. It never
 * starts in an app that isn't debuggable, whatever the build setup says.
 */
public object Lantern {
    internal const val LOG_TAG: String = "Lantern"

    private val launcher = Launcher()
    private val dataStores = DataStoreRegistry()

    /**
     * What the HTTP hooks record into. It lives as long as the process, like the hooks in the
     * app's clients, and records only while Lantern runs.
     */
    internal val network = NetworkCapture(NetworkRecorder(), ResponseMocks(), isRunning = { launcher.isRunning })

    /**
     * Starts listening for Lantern hosts. Safe to call more than once, from any thread.
     * Call it yourself only if you removed the AndroidX Startup initializer (see README).
     */
    @JvmStatic
    public fun start(context: Context) {
        val application = context.applicationContext
        val result = launcher.start(BuildGuard.isDebuggable(application)) { AndroidRuntime.create(application, dataStores, network) }
        if (result is StartResult.Refused) Log.w(LOG_TAG, "Lantern refused to start: ${result.reason}")
    }

    /** Stops listening and disconnects every host. */
    @JvmStatic
    public fun stop() {
        launcher.stop()
    }

    /**
     * Lets hosts edit a Jetpack DataStore of Preferences, and shows its changes the moment the
     * app makes them. Call it where the app creates the DataStore:
     *
     * ```kotlin
     * val Context.settings by preferencesDataStore(name = "settings")
     * Lantern.registerDataStore("settings", context.settings)
     * ```
     *
     * Without it, hosts still see the DataStore (as the suite `datastore/<name>`), read-only:
     * DataStore allows one instance per file, so Lantern never opens one itself and writes
     * only through the app's.
     *
     * @param name the name given to `preferencesDataStore`, which is the file name
     *   `files/datastore/<name>.preferences_pb` without its extension. Registering the same
     *   name again replaces the earlier instance.
     * @throws IllegalArgumentException when [name] can't be a file name (empty, or with a `/`).
     */
    @JvmStatic
    public fun registerDataStore(name: String, dataStore: DataStore<Preferences>) {
        dataStores.register(name, RegisteredDataStore(name, dataStore))
    }

    /** Whether Lantern is listening for hosts. */
    @JvmStatic
    public val isRunning: Boolean get() = launcher.isRunning
}
