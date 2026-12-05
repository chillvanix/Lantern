//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.agent

/** Whether an app was built with Lantern's SDK, in which case the SDK wins over the agent. */
internal object EmbeddedSdk {
    /**
     * A class of the SDK's runtime, which `lantern-no-op` doesn't have: an app built with the
     * no-op artifact can't start anything, so the agent may still run in it. It is the
     * counterpart of the class Inject/ looks for on iOS.
     */
    const val RUNTIME_CLASS_NAME: String = "dev.lantern.android.runtime.LanternRuntime"

    /**
     * Asks the app's own class loader, without initializing anything: the agent's copy of the
     * SDK lives in another loader and never answers for the app.
     */
    fun isIn(appClassLoader: ClassLoader): Boolean =
        try {
            appClassLoader.loadClass(RUNTIME_CLASS_NAME)
            true
        } catch (_: ClassNotFoundException) {
            false
        }
}
