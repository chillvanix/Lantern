//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android

import timber.log.Timber

/** A Timber tree that drops every line: release builds send nothing to Lantern. */
public class LanternTree : Timber.Tree() {
    override fun isLoggable(tag: String?, priority: Int): Boolean = false

    override fun log(priority: Int, tag: String?, message: String, t: Throwable?) {
        // Never called: isLoggable refuses every line, so Timber doesn't even format it.
    }
}
