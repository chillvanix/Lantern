//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android

import android.content.Context
import android.util.Log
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

    /**
     * Starts listening for Lantern hosts. Safe to call more than once, from any thread.
     * Call it yourself only if you removed the AndroidX Startup initializer (see README).
     */
    @JvmStatic
    public fun start(context: Context) {
        val application = context.applicationContext
        val result = launcher.start(BuildGuard.isDebuggable(application)) { AndroidRuntime.create(application) }
        if (result is StartResult.Refused) Log.w(LOG_TAG, "Lantern refused to start: ${result.reason}")
    }

    /** Stops listening and disconnects every host. */
    @JvmStatic
    public fun stop() {
        launcher.stop()
    }

    /** Whether Lantern is listening for hosts. */
    @JvmStatic
    public val isRunning: Boolean get() = launcher.isRunning
}
