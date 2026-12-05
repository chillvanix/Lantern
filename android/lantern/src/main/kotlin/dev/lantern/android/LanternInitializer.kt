//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android

import android.content.Context
import androidx.startup.Initializer

/**
 * Starts Lantern with the app process (docs/protocol.md §10.6), so that a debug dependency
 * is the whole setup. Declared in the SDK's manifest; an app removes it with
 * `tools:node="remove"` to call [Lantern.start] itself.
 *
 * The start is cheap: it only launches the runtime's coroutines. Binding the socket and
 * describing the app happen off the main thread.
 */
public class LanternInitializer : Initializer<Lantern> {
    override fun create(context: Context): Lantern {
        Lantern.start(context)
        return Lantern
    }

    override fun dependencies(): List<Class<out Initializer<*>>> = emptyList()
}
