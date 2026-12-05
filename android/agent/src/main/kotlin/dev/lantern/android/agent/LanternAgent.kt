//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.agent

import android.app.Application
import android.util.Log
import dev.lantern.android.Lantern

/**
 * The Kotlin half of Lantern's agent: what the native agent (src/main/cpp) calls from the
 * hooks it set in an app built without Lantern. It decides nothing about inspecting: it
 * starts the SDK's own code, through the SDK's public API, the way an app that added the
 * dependency would — [Lantern.start] when the Application exists, and `addLantern()` on each
 * OkHttp client the app builds. So the agent is the SDK, not a copy of it, and the SDK's
 * build guard applies unchanged: an app that isn't debuggable is refused.
 *
 * The native agent loads this class from the agent's bundle, in a class loader of its own
 * (see managed_agent.h), and calls it on the app's threads. Its functions are the contract
 * with that code: their names and signatures are looked up by JNI.
 */
public object LanternAgent {
    private const val TAG = "Lantern"

    /**
     * Whether the agent runs in the app whose classes [appClassLoader] loads: not when the app
     * embeds the SDK, which starts itself with the app's own setup (its registered DataStores,
     * the clients it gave `addLantern()`) and which a second copy would only duplicate — the
     * rule Inject/ follows on iOS. Called once, before any of the others.
     */
    @JvmStatic
    public fun attach(appClassLoader: ClassLoader): Boolean = guarded("decide whether to run", fallback = false) {
        if (EmbeddedSdk.isIn(appClassLoader)) {
            Log.i(TAG, "This app embeds the Lantern SDK, which starts by itself; Lantern's agent stays off.")
            false
        } else {
            true
        }
    }

    /** Starts Lantern in [application], just before its `onCreate` (or at once, attached to a running app). */
    @JvmStatic
    public fun applicationCreated(application: Application) {
        guarded("start Lantern", fallback = Unit) {
            Lantern.start(application)
            if (Lantern.isRunning) Log.i(TAG, "Lantern's agent started Lantern in ${application.packageName}.")
        }
    }

    /**
     * Adds Lantern to the `OkHttpClient.Builder` the app is building a client from. Typed
     * [Any] so that this class never refers to OkHttp, which an app may not have.
     */
    @JvmStatic
    public fun okHttpClientBuilding(builder: Any) {
        guarded("add Lantern to an OkHttp client", fallback = Unit) { OkHttpHook.prepare(builder) }
    }

    /**
     * Runs [block], logging anything it throws instead of letting it reach the app: the hooks
     * run inside the app's own calls, and a fault in the agent must never become the app's
     * crash. `Throwable` on purpose: a `LinkageError` from an unusual app is exactly the case.
     */
    private inline fun <T> guarded(what: String, fallback: T, block: () -> T): T =
        try {
            block()
        } catch (failure: Throwable) {
            Log.e(TAG, "Lantern's agent couldn't $what.", failure)
            fallback
        }
}
