//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android

import android.content.Context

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
    public val isRunning: Boolean get() = false
}
