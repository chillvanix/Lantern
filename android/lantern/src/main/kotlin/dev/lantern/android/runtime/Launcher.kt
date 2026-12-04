//
//  Lantern — https://github.com/chillvanix/Lantern
//  Copyright © 2026 Ivan Basai. Licensed under the MIT License.
//

package dev.lantern.android.runtime

import android.content.Context
import android.content.pm.ApplicationInfo

/** What can be started once and stopped: the runtime, as the [Launcher] sees it. */
internal interface Startable {
    fun start()

    fun stop()
}

internal sealed interface StartResult {
    data object Started : StartResult

    data object AlreadyRunning : StartResult

    data class Refused(val reason: String) : StartResult
}

/**
 * Keeps Lantern out of builds that reach users: the Android counterpart of the Swift
 * SDK's build guard (docs/protocol.md §10.6).
 *
 * The rule is the platform's own definition of a development build, the `debuggable` flag
 * — set for debug builds, never for a store upload (Play refuses debuggable apps). There
 * is no switch to override it: a staging build that wants Lantern is made debuggable.
 */
internal object BuildGuard {
    fun isDebuggable(context: Context): Boolean = (context.applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0

    fun decide(isDebuggable: Boolean): StartResult? =
        if (isDebuggable) null else StartResult.Refused("the app is not debuggable. Lantern runs in debug builds only.")
}

/**
 * Starts and stops one runtime at a time, from any thread.
 *
 * [start] and [stop] are synchronized and do little — the runtime launches its own
 * coroutines — so calling them on the main thread is fine.
 */
internal class Launcher {
    private var runtime: Startable? = null

    val isRunning: Boolean
        @Synchronized get() = runtime != null

    /** Starts a runtime made by [makeRuntime], unless one runs already or the build guard refuses. */
    @Synchronized
    fun start(isDebuggable: Boolean, makeRuntime: () -> Startable): StartResult {
        BuildGuard.decide(isDebuggable)?.let { return it }
        if (runtime != null) return StartResult.AlreadyRunning
        runtime = makeRuntime().also { it.start() }
        return StartResult.Started
    }

    @Synchronized
    fun stop() {
        runtime?.stop()
        runtime = null
    }
}
